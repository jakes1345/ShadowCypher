#include "ChatPage.h"
#include "../theme.h"
#include <QVBoxLayout>
#include <QHBoxLayout>
#include <QScrollBar>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSettings>
#include <QUrl>
#include <QNetworkProxy>
#include <QNetworkRequest>
#include <QResizeEvent>
#include <QTimer>
#include <QApplication>
#include <QJsonArray>
#include <QDialog>
#include <QPointer>
#include "../api/ApiClient.h"
#include "../chat/ChatCrypto.h"
#include "../crypto/IdentitySession.h"
#include "../widgets/UnlockKeyDialog.h"

namespace {
constexpr int kMaxText = 2000;       // chat_e2ee.ts MAX_TEXT
constexpr int kMaxEnvelope = 16000;  // chat_e2ee.ts MAX_ENVELOPE

QString joinHandles(const QStringList& handles) {
    QStringList at;
    for (const auto& h : handles) at << "@" + h;
    return at.join(", ");
}
}  // namespace

// ── Room password (open rooms) ───────────────────────────────────────────────

void ChatPage::toggleRoomKey() {
    if (!m_roomKey.isEmpty()) {
        m_roomKey.clear();
        m_passInput->clear();
        updateEncryptionUi();
        joinRoom();   // show the history again, locked
        return;
    }
    const QString pw = m_passInput->text();
    if (pw.isEmpty()) {
        appendBubble("SYSTEM", "Enter the room's password first. Everyone in the room uses the same one, "
                               "on the web app and here.", false);
        return;
    }
    QApplication::setOverrideCursor(Qt::WaitCursor);
    m_roomKey = chatcrypto::deriveKey(pw);
    QApplication::restoreOverrideCursor();
    m_passInput->clear();
    if (m_roomKey.isEmpty()) {
        appendBubble("SYSTEM", "Could not derive a key from that password.", false);
        return;
    }
    updateEncryptionUi();
    joinRoom();       // the server re-sends the history; it opens with the key now
}

void ChatPage::updateEncryptionUi() {
    enum Tone { Ok, Warn, Bad };
    auto paint = [this](const QString& text, const QString& notice, Tone tone) {
        const char* color = tone == Ok ? "#00ff9d" : tone == Bad ? "#ff6b6b" : "#ffb84d";
        const char* border = tone == Ok ? "rgba(0,255,157,0.25)" : tone == Bad ? "rgba(255,77,77,0.5)" : "rgba(255,184,77,0.35)";
        m_encBtn->setText(text);
        m_encBtn->setStyleSheet(QString("QPushButton { color: %1; font-family: 'JetBrains Mono'; font-size: 9px; "
                                        "letter-spacing: 1.5px; border: 1px solid %2; border-radius: 3px; "
                                        "padding: 3px 8px; background: transparent; }"
                                        "QPushButton:hover { background: rgba(255,255,255,0.04); }")
                                    .arg(color, border));
        m_encNotice->setText(notice);
        m_encNotice->setStyleSheet(QString("color: %1; font-size: 11px;").arg(tone == Ok ? "#10b981" : color));
    };

    const bool open = m_mode == Mode::Open;
    m_passInput->setVisible(open && m_roomKey.isEmpty());
    m_unlockBtn->setVisible(open);

    switch (m_mode) {
    case Mode::E2ee:
        paint("🔒 END-TO-END ENCRYPTED",
              "Only the people in this conversation can read it: messages are encrypted on this computer to each "
              "of them and signed by the sender, and the server stores only ciphertext. Click the lock to compare "
              "key fingerprints.", Ok);
        m_encBtn->setToolTip("Click to compare key fingerprints");
        m_msgInput->setPlaceholderText("Type a message… (end-to-end encrypted)");
        return;
    case Mode::Loading:
        paint("… CHECKING KEYS", "Checking encryption keys…", Warn);
        m_msgInput->setPlaceholderText("Checking encryption keys…");
        return;
    case Mode::Missing:
        paint("🔓 NOT ENCRYPTED",
              QString("%1 %2 no encryption key yet, so messages here are not end-to-end encrypted. Click for details.")
                  .arg(joinHandles(m_room.missing), m_room.missing.size() > 1 ? "have" : "has"), Warn);
        m_msgInput->setPlaceholderText("Type a message… (NOT end-to-end encrypted)");
        return;
    case Mode::Changed:
        paint("⚠ KEY CHANGED", "Someone's encryption key changed. Click ⚠ KEY CHANGED to check it before sending.", Bad);
        m_msgInput->setPlaceholderText("Sending is stopped until you check the changed key");
        return;
    case Mode::Invalid:
        paint("⚠ KEY PROBLEM", "A key from the server did not check out. Sending is stopped. Click ⚠ KEY PROBLEM for details.", Bad);
        m_msgInput->setPlaceholderText("Sending is stopped: a key did not check out");
        return;
    case Mode::NoKey:
        paint("🔒 LOCKED",
              "This conversation is end-to-end encrypted. Click 🔒 LOCKED and enter your account password to "
              "unlock your key and read and send messages here.", Warn);
        m_msgInput->setPlaceholderText("Unlock your key to send here");
        return;
    case Mode::Open:
        break;
    }

    const bool on = !m_roomKey.isEmpty();
    paint(on ? "🔒 ENCRYPTED" : "🔓 NOT ENCRYPTED",
          on ? "Messages you send are encrypted with the room password (AES-256-GCM) before they leave this "
               "computer. Only people who entered the same password, here or on the web, can read them."
             : "This room is open to everyone signed in, so it is not end-to-end encrypted: the server can read "
               "what you send. Enter a password shared with the people you want to read it to encrypt your "
               "messages and read encrypted ones.",
          on ? Ok : Warn);
    m_unlockBtn->setText(on ? "FORGET PASSWORD" : "SET PASSWORD");
    m_msgInput->setPlaceholderText(on ? "Type a message… (encrypted)" : "Type a message… (NOT encrypted)");
}

// ── End-to-end encryption (DMs and team rooms) ───────────────────────────────

// Works out the room's mode (chatLoadRoomCrypto in the web app), then connects.
void ChatPage::loadRoomCrypto() {
    const int gen = ++m_roomGen;
    m_mode = Mode::Loading;
    m_room = chate2ee::Room{};
    updateEncryptionUi();

    auto* session = IdentitySession::instance();
    session->loadAccount(this, [this, gen, session](bool ok, QString error) {
        if (gen != m_roomGen) return;
        if (!ok) {
            m_mode = Mode::Invalid;
            m_room.invalid = {{"you", error}};
            updateEncryptionUi();
            connectWebSocket();
            return;
        }
        m_myUserId = session->userId();
        ApiClient::instance()->get("/v1/chat/keys?room=" + QUrl::toPercentEncoding(m_currentRoom), this,
                                   [this, gen, session](bool ok, QJsonDocument doc, int status) {
            if (gen != m_roomGen) return;
            const QJsonObject o = doc.object();
            if (!ok && status == 404) {
                m_mode = Mode::Open;                  // no such room: joining reports it
            } else if (!ok) {
                m_mode = Mode::Invalid;
                m_room.invalid = {{"keys", QString("could not load the room's keys (HTTP %1)").arg(status)}};
            } else if (!o.value("encrypted").toBool()) {
                m_mode = Mode::Open;
            } else {
                m_room = chate2ee::prepareRoom(o.value("members").toArray(), session->userId(), session->key());
                switch (m_room.status) {
                case chate2ee::Status::Ready:   m_mode = Mode::E2ee; break;
                case chate2ee::Status::Missing: m_mode = Mode::Missing; break;
                case chate2ee::Status::Changed: m_mode = Mode::Changed; break;
                case chate2ee::Status::Invalid: m_mode = Mode::Invalid; break;
                case chate2ee::Status::NoKey:   m_mode = Mode::NoKey; break;
                }
                if (m_room.status == chate2ee::Status::Ready)
                    chate2ee::pinRecipients(session->userId(), m_room.recipients);
            }
            if (m_mode != Mode::Open) m_roomKey.clear();   // a room password is for open rooms only
            updateEncryptionUi();
            connectWebSocket();
        });
    });
}

// chatShowCryptoInfo in the web app.
void ChatPage::showCryptoInfo() {
    if (m_mode == Mode::Open) { m_passInput->setFocus(); return; }
    if (m_mode == Mode::Loading) return;
    if (m_mode == Mode::NoKey) {
        if (UnlockKeyDialog::ensureUnlocked(this, "This conversation is end-to-end encrypted, and your key is "
                                                  "unlocked only with your password."))
            joinRoom();
        return;
    }

    QDialog dlg(this);
    dlg.setWindowTitle("Encryption");
    dlg.setMinimumWidth(520);
    dlg.setStyleSheet("QDialog { background: #14101c; } QLabel { color: #ddd; font-size: 12px; }");
    auto* lay = new QVBoxLayout(&dlg);
    lay->setContentsMargins(22, 20, 22, 18);
    auto* h = new QLabel;
    h->setStyleSheet("color: #fff; font-size: 14px; font-weight: 700;");
    auto* p = new QLabel;
    p->setWordWrap(true);
    lay->addWidget(h);
    lay->addWidget(p);
    auto line = [&](const QString& label, const QString& value, bool warn) {
        auto* l = new QLabel(QString("<div style='color:%1'>%2</div><div style='color:#94a3b8'>%3</div>")
                                 .arg(warn ? "#ff6b6b" : "#fff", label.toHtmlEscaped(), value.toHtmlEscaped()));
        l->setTextFormat(Qt::RichText);
        l->setTextInteractionFlags(Qt::TextSelectableByMouse);
        l->setStyleSheet("font-family: 'JetBrains Mono'; font-size: 11px;");
        lay->addWidget(l);
    };

    if (m_mode == Mode::E2ee || m_mode == Mode::Changed) {
        h->setText(m_mode == Mode::E2ee ? "End-to-end encrypted" : "An encryption key changed");
        p->setText(m_mode == Mode::E2ee
            ? "Messages are encrypted on this computer to each person below and signed by the sender. The server "
              "stores only ciphertext. To be sure nobody is in the middle, compare these fingerprints with each "
              "person another way (in person or on a call)."
            : "This can mean they reset their account or recovered it without their recovery phrase. It can also "
              "mean someone is trying to read this conversation. Check the new fingerprint with them another way "
              "before you accept it.");
        for (const auto& r : m_room.recipients) {
            const chate2ee::Changed* ch = nullptr;
            for (const auto& c : m_room.changed) if (c.userId == r.userId) ch = &c;
            line("@" + r.handle + (r.userId == m_myUserId ? " (you)" : "") + (ch ? ": NEW KEY" : ""),
                 chate2ee::formatFingerprint(r.fingerprint)
                     + (ch ? "  (was " + chate2ee::formatFingerprint(ch->previous) + ")" : ""),
                 ch != nullptr);
        }
    } else if (m_mode == Mode::Missing) {
        h->setText("Not end-to-end encrypted");
        p->setText(QString("%1 %2 no encryption key yet. A key is made the next time they sign in on the web app. "
                           "Until then, messages here are stored readable by the server, as in an open room.")
                       .arg(joinHandles(m_room.missing), m_room.missing.size() > 1 ? "have" : "has"));
    } else if (m_mode == Mode::Invalid) {
        h->setText("A key did not check out");
        p->setText("Sending is stopped so nothing goes to the wrong key.");
        for (const auto& i : m_room.invalid) line("@" + i.handle, i.reason, true);
    }

    auto* buttons = new QHBoxLayout;
    buttons->addStretch();
    auto* close = new QPushButton("Close");
    QObject::connect(close, &QPushButton::clicked, &dlg, &QDialog::reject);
    buttons->addWidget(close);
    if (m_mode == Mode::Changed) {
        auto* accept = new QPushButton("I checked it: use the new key");
        QObject::connect(accept, &QPushButton::clicked, &dlg, &QDialog::accept);
        buttons->addWidget(accept);
    }
    lay->addLayout(buttons);
    if (dlg.exec() == QDialog::Accepted && m_mode == Mode::Changed) {
        chate2ee::pinRecipients(m_myUserId, m_room.recipients);
        m_room.changed.clear();
        m_room.status = chate2ee::Status::Ready;
        m_mode = Mode::E2ee;
        updateEncryptionUi();
    }
}

// The key the web app would check a message's signature against: the member's,
// or else the one published for the sender's handle.
void ChatPage::lookupSenderKey(const QString& handle, std::function<void()> then) {
    if (handle.isEmpty() || m_senderKeys.contains(handle)) { then(); return; }
    QPointer<ChatPage> self(this);
    ApiClient::instance()->get("/v1/identity/lookup?handle=" + QUrl::toPercentEncoding(handle), this,
                               [self, handle, then](bool ok, QJsonDocument doc, int) {
        if (!self) return;
        std::optional<e2ee::PublicKey> key;
        if (ok) {
            const QJsonObject o = doc.object();
            key = e2ee::readPublicKey(o.value("public_key").toString().toUtf8(), o.value("fingerprint").toString(), handle);
        }
        self->m_senderKeys.insert(handle, key);
        then();
    });
}

void ChatPage::showE2eeMessage(const QJsonObject& m, const QString& label, bool isSelf) {
    const auto* key = IdentitySession::instance()->key();
    if (!key) {
        appendBubble(label, "[end-to-end encrypted: unlock your key to read it]", isSelf);
        return;
    }
    const QString content = m.value("content").toString();
    const QString userId = m.value("user_id").toString();
    const QString handle = m.value("nick").toString().toLower();

    const e2ee::PublicKey* sender = nullptr;
    for (const auto& r : m_room.recipients) if (r.userId == userId) sender = &r;
    if (!sender && m_senderKeys.contains(handle) && m_senderKeys[handle]) sender = &*m_senderKeys[handle];

    const auto opened = key->decryptChat(content, sender);
    if (!opened) {
        appendBubble(label, "[end-to-end encrypted, but not to your current key]", isSelf);
        return;
    }
    QPointer<QWidget> bubble = appendBubble(label, opened->text, isSelf);
    const QString nick = m.value("nick").toString("?");
    auto warn = [this, bubble, nick](e2ee::Verified v) {
        if (!bubble || v == e2ee::Verified::Yes) return;
        addBubbleWarning(bubble, v == e2ee::Verified::No
            ? "⚠ Could not confirm this came from @" + nick + ": the signature does not match their key."
            : QStringLiteral("⚠ Sender not verified: their key could not be found."));
    };
    if (sender || handle.isEmpty() || m_senderKeys.contains(handle)) { warn(opened->verified); return; }

    // Not a member now (someone who left?): check against their published key.
    const int gen = m_roomGen;
    lookupSenderKey(handle, [this, gen, content, handle, warn]() {
        if (gen != m_roomGen) return;
        const auto* k = IdentitySession::instance()->key();
        const auto& found = m_senderKeys.value(handle);
        if (!k || !found) { warn(e2ee::Verified::Unknown); return; }
        const auto again = k->decryptChat(content, &*found);
        warn(again ? again->verified : e2ee::Verified::Unknown);
    });
}

// ── Constructor ──────────────────────────────────────────────────────────────

ChatPage::ChatPage(IpcClient* ipc, QWidget* parent)
    : QWidget(parent), m_ipc(ipc),
      m_socket(new QWebSocket(QString(), QWebSocketProtocol::VersionLatest, this))
{
    QSettings settings;
    m_torEnabled  = settings.value("chat/tor_enabled", false).toBool();
    m_currentRoom = "global";   // the room every account can join (migration 0014)

    // The same server the rest of the app talks to, over WebSocket.
    QUrl ws(ApiClient::instance()->apiBase());
    ws.setScheme(ws.scheme() == "http" ? "ws" : "wss");
    ws.setPath("/v1/chat/ws");
    m_serverUrl = ws.toString();

    buildUi();
    updateEncryptionUi();

    // Our own user id (to tell our messages, echoed back by the server, from
    // others') comes from IdentitySession when the room's keys are loaded.

    // Unlocking or forgetting the key changes what this room can show: reload it.
    connect(IdentitySession::instance(), &IdentitySession::unlockedChanged, this, [this]() {
        if (m_mode != Mode::Open) joinRoom();
    });

    connect(m_socket, &QWebSocket::connected,           this, &ChatPage::onWsConnected);
    connect(m_socket, &QWebSocket::disconnected,        this, &ChatPage::onWsDisconnected);
    connect(m_socket, &QWebSocket::textMessageReceived, this, &ChatPage::onTextMessageReceived);
    connect(m_socket, QOverload<QAbstractSocket::SocketError>::of(&QWebSocket::error),
            this, &ChatPage::onWsError);

    if (m_ipc) {
        connect(m_ipc, &IpcClient::resultReady, this, &ChatPage::onIpcResult);
        connect(m_ipc, &IpcClient::connected, this, [this]() {
            // Probe Ghost Mode state to auto-enable Tor if already active
            m_statusReqId = m_ipc->call("ghost_mode_status");
        });
    }

    // Apply proxy and connect after event loop starts to avoid signal ordering issues
    QTimer::singleShot(0, this, [this]() { joinRoom(); });
}

// ── UI ───────────────────────────────────────────────────────────────────────

void ChatPage::buildUi() {
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(20, 14, 20, 14);
    lay->setSpacing(10);

    // ── Header ──
    auto* header = new QHBoxLayout;
    auto* title = new QLabel;
    title->setText("<span style='font-weight:900;font-size:16px;color:#b44aff;"
                   "letter-spacing:2px;'>CHAT</span>");
    title->setTextFormat(Qt::RichText);
    header->addWidget(title);
    header->addStretch();

    m_encBtn = new QPushButton;
    m_encBtn->setCursor(Qt::PointingHandCursor);
    connect(m_encBtn, &QPushButton::clicked, this, &ChatPage::showCryptoInfo);
    header->addWidget(m_encBtn);
    lay->addLayout(header);

    // ── Top bar ──
    auto* topBar = new QHBoxLayout;

    auto* roomLabel = new QLabel("ROOM");
    roomLabel->setStyleSheet(
        "color: #475569; font-family: 'JetBrains Mono'; font-size: 10px; letter-spacing: 1.5px;"
    );
    topBar->addWidget(roomLabel);

    m_roomInput = new QLineEdit(m_currentRoom);
    m_roomInput->setFixedWidth(160);
    m_roomInput->setStyleSheet(R"(
        QLineEdit {
            background: #111827; color: #e2e8f0;
            border: 1px solid rgba(180,74,255,0.25); border-radius: 6px;
            font-family: 'JetBrains Mono'; font-size: 12px; padding: 6px 10px;
        }
        QLineEdit:focus { border-color: rgba(180,74,255,0.55); }
    )");
    topBar->addWidget(m_roomInput);

    m_joinBtn = new QPushButton("JOIN");
    m_joinBtn->setStyleSheet(R"(
        QPushButton {
            background: rgba(180,74,255,0.12); border: 1px solid rgba(180,74,255,0.35);
            color: #b44aff; font-family: 'JetBrains Mono'; font-size: 10px;
            letter-spacing: 1px; padding: 6px 16px; border-radius: 6px; font-weight: 700;
        }
        QPushButton:hover { background: rgba(180,74,255,0.22); }
    )");
    connect(m_joinBtn, &QPushButton::clicked, this, &ChatPage::joinRoom);
    topBar->addWidget(m_joinBtn);

    topBar->addSpacing(12);
    m_passInput = new QLineEdit;
    m_passInput->setEchoMode(QLineEdit::Password);
    m_passInput->setPlaceholderText("Room password");
    m_passInput->setFixedWidth(170);
    m_passInput->setStyleSheet(m_roomInput->styleSheet());
    topBar->addWidget(m_passInput);
    m_unlockBtn = new QPushButton;
    m_unlockBtn->setStyleSheet(m_joinBtn->styleSheet());
    connect(m_unlockBtn, &QPushButton::clicked, this, &ChatPage::toggleRoomKey);
    connect(m_passInput, &QLineEdit::returnPressed, this, &ChatPage::toggleRoomKey);
    topBar->addWidget(m_unlockBtn);

    topBar->addStretch();

    // Tor toggle
    m_torBtn = new QPushButton(m_torEnabled ? "🧅 TOR ON" : "🧅 TOR");
    m_torBtn->setCheckable(true);
    m_torBtn->setChecked(m_torEnabled);
    auto torStyle = [](bool on) -> QString {
        return on
            ? "QPushButton { background: rgba(0,255,157,0.12); border: 1px solid rgba(0,255,157,0.4); "
              "color: #00ff9d; font-family: 'JetBrains Mono'; font-size: 9px; "
              "letter-spacing: 1px; padding: 6px 10px; border-radius: 6px; font-weight: 700; }"
            : "QPushButton { background: transparent; border: 1px solid rgba(255,255,255,0.1); "
              "color: #334155; font-family: 'JetBrains Mono'; font-size: 9px; "
              "letter-spacing: 1px; padding: 6px 10px; border-radius: 6px; }";
    };
    m_torBtn->setStyleSheet(torStyle(m_torEnabled));
    connect(m_torBtn, &QPushButton::toggled, this, [this, torStyle](bool on) {
        m_torEnabled = on;
        m_torBtn->setText(on ? "🧅 TOR ON" : "🧅 TOR");
        m_torBtn->setStyleSheet(torStyle(on));
        QSettings().setValue("chat/tor_enabled", on);
        toggleTor();
    });
    topBar->addWidget(m_torBtn);

    // Connection dot
    m_connDot = new QLabel("●");
    m_connDot->setStyleSheet("color: #334155; font-size: 14px; margin-left: 6px;");
    m_connDot->setToolTip("WebSocket: disconnected");
    topBar->addWidget(m_connDot);

    lay->addLayout(topBar);

    m_encNotice = new QLabel;
    m_encNotice->setWordWrap(true);
    lay->addWidget(m_encNotice);

    // Separator
    auto* sep = new QFrame;
    sep->setFrameShape(QFrame::HLine);
    sep->setStyleSheet("color: rgba(255,255,255,0.06);");
    lay->addWidget(sep);

    // ── Message area ──
    m_scrollArea = new QScrollArea;
    m_scrollArea->setWidgetResizable(true);
    m_scrollArea->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    m_scrollArea->setStyleSheet(R"(
        QScrollArea {
            background: #060810;
            border: 1px solid rgba(255,255,255,0.06);
            border-radius: 10px;
        }
        QScrollArea > QWidget > QWidget { background: #060810; }
    )");

    m_bubblesWidget = new QWidget;
    m_bubblesWidget->setStyleSheet("background: #060810;");
    m_bubblesLayout = new QVBoxLayout(m_bubblesWidget);
    m_bubblesLayout->setContentsMargins(12, 12, 12, 12);
    m_bubblesLayout->setSpacing(8);
    m_bubblesLayout->addStretch();

    m_scrollArea->setWidget(m_bubblesWidget);
    lay->addWidget(m_scrollArea, 1);

    // ── Bottom bar ──
    auto* bottomBar = new QHBoxLayout;

    m_msgInput = new QLineEdit;
    m_msgInput->setStyleSheet(R"(
        QLineEdit {
            background: #111827; color: #e2e8f0;
            border: 1px solid rgba(180,74,255,0.25); border-radius: 8px;
            font-size: 13px; padding: 10px 14px;
        }
        QLineEdit:focus { border-color: rgba(180,74,255,0.6); }
    )");
    connect(m_msgInput, &QLineEdit::returnPressed, this, &ChatPage::sendMessage);
    bottomBar->addWidget(m_msgInput, 1);

    m_sendBtn = new QPushButton("SEND");
    m_sendBtn->setStyleSheet(R"(
        QPushButton {
            background: rgba(180,74,255,0.18); border: 1px solid rgba(180,74,255,0.45);
            color: #b44aff; font-family: 'JetBrains Mono'; font-size: 11px;
            letter-spacing: 1px; padding: 10px 22px; border-radius: 8px; font-weight: 700;
        }
        QPushButton:hover { background: rgba(180,74,255,0.30); }
        QPushButton:disabled { color: #334155; border-color: #1e293b; background: transparent; }
    )");
    connect(m_sendBtn, &QPushButton::clicked, this, &ChatPage::sendMessage);
    bottomBar->addWidget(m_sendBtn);

    lay->addLayout(bottomBar);
}

// ── Resize — update bubble max widths ────────────────────────────────────────

void ChatPage::resizeEvent(QResizeEvent* event) {
    QWidget::resizeEvent(event);
    updateBubbleWidths();
}

void ChatPage::updateBubbleWidths() {
    int maxW = static_cast<int>(m_scrollArea->width() * 0.70);
    if (maxW < 100) return;
    for (int i = 0; i < m_bubblesLayout->count(); ++i) {
        auto* item = m_bubblesLayout->itemAt(i);
        if (item && item->widget())
            item->widget()->setMaximumWidth(maxW);
    }
}

// ── WebSocket management ─────────────────────────────────────────────────────

void ChatPage::applyProxy() {
    if (m_torEnabled) {
        QNetworkProxy proxy(QNetworkProxy::Socks5Proxy, "127.0.0.1", 9050);
        m_socket->setProxy(proxy);
    } else {
        m_socket->setProxy(QNetworkProxy::NoProxy);
    }
}

void ChatPage::connectWebSocket() {
    if (m_socket->state() != QAbstractSocket::UnconnectedState)
        m_socket->close();

    // Read it each time: it changes when the user signs in again.
    m_apiKey = ApiClient::instance()->apiKey();

    applyProxy();

    QNetworkRequest req(QUrl(m_serverUrl + "?room=" + QUrl::toPercentEncoding(m_currentRoom)));
    if (!m_apiKey.isEmpty())
        req.setRawHeader("Authorization", ("Bearer " + m_apiKey).toUtf8());

    m_socket->open(req);
}

void ChatPage::joinRoom() {
    m_reconnecting = false;
    m_everConnected = false;
    QString room = m_roomInput->text().trimmed();
    if (room.isEmpty()) room = "global";
    m_currentRoom = room;
    m_roomInput->setText(room);
    clearBubbles();
    if (m_socket->state() != QAbstractSocket::UnconnectedState) m_socket->close();
    loadRoomCrypto();   // connects once it knows how the room is encrypted
}

void ChatPage::toggleTor() {
    // Reconnect with new proxy setting
    appendBubble("SYSTEM",
        m_torEnabled
            ? "Tor routing enabled — reconnecting via SOCKS5 127.0.0.1:9050"
            : "Tor routing disabled — reconnecting directly",
        false);
    joinRoom();
}

void ChatPage::scheduleReconnect() {
    if (m_reconnecting) return;
    if (!m_everConnected) {
        // Never got in: retrying will not help (no such room, no access, or offline).
        appendBubble("SYSTEM", "Could not join #" + m_currentRoom + ": " + m_socket->errorString()
                     + ". Check the room name (rooms are created on the web app), then click JOIN.", false);
        return;
    }
    m_reconnecting = true;
    appendBubble("SYSTEM", "Connection lost — reconnecting in 5s…", false);
    QTimer::singleShot(5000, this, [this]() {
        if (m_socket->state() == QAbstractSocket::UnconnectedState)
            connectWebSocket();
        m_reconnecting = false;
    });
}

// ── WebSocket callbacks ───────────────────────────────────────────────────────

void ChatPage::onWsConnected() {
    m_reconnecting = false;
    m_everConnected = true;
    m_connDot->setStyleSheet("color: #00ff9d; font-size: 14px; margin-left: 6px;");
    m_connDot->setToolTip("WebSocket: connected to #" + m_currentRoom
                         + (m_torEnabled ? " via Tor" : ""));
    QString how;
    switch (m_mode) {
    case Mode::E2ee:    how = " — end-to-end encrypted to each member's key"; break;
    case Mode::NoKey:   how = " — end-to-end encrypted; unlock your key to read it"; break;
    case Mode::Changed: how = " — an encryption key changed; check it before sending"; break;
    case Mode::Invalid: how = " — a key did not check out; sending is stopped"; break;
    case Mode::Missing: how = " — not end-to-end encrypted (someone has no key yet)"; break;
    default:
        how = m_roomKey.isEmpty() ? " — not end-to-end encrypted" : " — end-to-end encrypted with the room password";
    }
    appendBubble("SYSTEM", "Connected to #" + m_currentRoom + how + (m_torEnabled ? " · Tor routing active" : ""),
                 false);
}

void ChatPage::onWsDisconnected() {
    m_connDot->setStyleSheet("color: #334155; font-size: 14px; margin-left: 6px;");
    m_connDot->setToolTip("WebSocket: disconnected");
    if (m_everConnected) scheduleReconnect();   // a failed join is reported by onWsError
}

void ChatPage::onWsError(QAbstractSocket::SocketError) {
    QString errMsg = m_socket->errorString();
    if (m_torEnabled && errMsg.contains("refused", Qt::CaseInsensitive))
        appendBubble("SYSTEM", "Tor SOCKS5 refused — is Tor running? (systemctl start tor)", false);
    // disconnected() follows when a connection was up; schedule from there.
    if (!m_everConnected) scheduleReconnect();
}

// ── IPC — auto-sync Ghost Mode state ─────────────────────────────────────────

void ChatPage::onIpcResult(int id, QJsonObject result) {
    if (id != m_statusReqId) return;
    bool ghostActive = result.value("active").toBool();
    if (ghostActive && !m_torEnabled) {
        m_torEnabled = true;
        m_torBtn->setChecked(true);
        appendBubble("SYSTEM", "Ghost Mode detected — Tor routing auto-enabled", false);
    }
}

// ── Send / receive ────────────────────────────────────────────────────────────

void ChatPage::sendMessage() {
    QString text = m_msgInput->text().trimmed();
    if (text.isEmpty()) return;
    if (m_socket->state() != QAbstractSocket::ConnectedState) {
        appendBubble("SYSTEM", "Not connected — click JOIN to reconnect.", false);
        return;
    }

    if (text.size() > kMaxText) {
        appendBubble("SYSTEM", "That message is too long (2000 characters at most).", false);
        return;
    }

    // What is sent depends on the room (chatEncodeOutgoing in the web app).
    // Nothing is ever sent in the clear where encryption was expected.
    QString content = text;
    switch (m_mode) {
    case Mode::E2ee: {
        QString err;
        const auto* key = IdentitySession::instance()->key();
        const auto sealed = key ? key->encryptChat(text, m_room.recipients, &err) : std::nullopt;
        if (!sealed) {
            appendBubble("SYSTEM", "Encryption failed (" + (key ? err : QStringLiteral("your key is locked"))
                                   + "), so the message was not sent.", false);
            return;
        }
        content = *sealed;
        break;
    }
    case Mode::Changed:
        appendBubble("SYSTEM", "An encryption key changed. Click ⚠ KEY CHANGED and check it first.", false);
        return;
    case Mode::Invalid:
        appendBubble("SYSTEM", "A key did not check out, so sending is stopped. Click ⚠ KEY PROBLEM for details.", false);
        return;
    case Mode::NoKey:
        appendBubble("SYSTEM", "Unlock your key first (click 🔒 LOCKED) to send end-to-end encrypted messages here.", false);
        return;
    case Mode::Loading:
        appendBubble("SYSTEM", "Still checking encryption keys. Try again in a moment.", false);
        return;
    case Mode::Missing:
        break;   // someone has no key yet: the server takes plain text here, as the web app sends it
    case Mode::Open:
        if (!m_roomKey.isEmpty()) {
            const auto sealed = chatcrypto::encrypt(m_roomKey, text);
            if (!sealed) {
                appendBubble("SYSTEM", "Encryption failed, so the message was not sent.", false);
                return;
            }
            content = *sealed;
        }
        break;
    }
    if (content.size() > kMaxEnvelope) {
        appendBubble("SYSTEM", "That message is too long once encrypted. Send a shorter one.", false);
        return;
    }
    m_msgInput->clear();

    QJsonObject msg;
    msg["type"]    = "message";
    msg["content"] = content;
    m_socket->sendTextMessage(
        QString::fromUtf8(QJsonDocument(msg).toJson(QJsonDocument::Compact)));
    // The server sends it back to everyone in the room, us included; it shows then.
}

void ChatPage::showMessage(const QJsonObject& m) {
    const QString nick    = m.value("nick").toString("unknown");
    const QString content = m.value("content").toString();
    const bool isSelf     = !m_myUserId.isEmpty() && m.value("user_id").toString() == m_myUserId;

    QString text, label = nick;
    if (chate2ee::isE2ee(content)) {
        showE2eeMessage(m, label, isSelf);
        return;
    } else if (chatcrypto::isEncrypted(content)) {
        if (m_roomKey.isEmpty())
            text = "[encrypted — enter the room password to read]";
        else
            text = chatcrypto::decrypt(m_roomKey, content)
                       .value_or("[encrypted — wrong room password, or the message is damaged]");
    } else {
        text = content;
        if (!m_roomKey.isEmpty() || m_mode == Mode::E2ee) label += " · not encrypted";
    }
    appendBubble(label, text, isSelf);
}

void ChatPage::onTextMessageReceived(const QString& raw) {
    QJsonParseError err;
    QJsonDocument doc = QJsonDocument::fromJson(raw.toUtf8(), &err);
    if (err.error != QJsonParseError::NoError || !doc.isObject()) return;

    const QJsonObject obj = doc.object();
    const QString type = obj.value("type").toString();
    if (type == "history") {
        for (const QJsonValue& v : obj.value("messages").toArray())
            showMessage(v.toObject());
    } else if (type == "message") {
        showMessage(obj);
    } else if (type == "error") {
        const QString code = obj.value("message").toString();
        QString text = "Server: " + code;
        if (code == "end_to_end_required")
            text = "Not sent: this conversation is end-to-end encrypted, so plain messages are refused. "
                   "Click JOIN to reload the room's keys and try again.";
        else if (code == "message_too_long")
            text = "Not sent: messages can be 2000 characters at most.";
        appendBubble("SYSTEM", text, false);
    }
}

// ── Bubble helpers ────────────────────────────────────────────────────────────

void ChatPage::clearBubbles() {
    while (m_bubblesLayout->count() > 1) {
        QLayoutItem* item = m_bubblesLayout->takeAt(0);
        if (item) {
            delete item->widget();
            delete item;
        }
    }
}

QWidget* ChatPage::appendBubble(const QString& sender, const QString& content, bool isSelf) {
    auto* row    = new QWidget;
    auto* rowLay = new QHBoxLayout(row);
    rowLay->setContentsMargins(0, 0, 0, 0);
    rowLay->setSpacing(0);
    row->setStyleSheet("background: transparent;");

    auto* col    = new QWidget;
    auto* colLay = new QVBoxLayout(col);
    colLay->setContentsMargins(0, 0, 0, 0);
    colLay->setSpacing(3);
    col->setStyleSheet("background: transparent;");

    // Set max width from current scroll area size, not widget()->width() which may be 0
    int maxW = static_cast<int>(m_scrollArea->width() * 0.70);
    if (maxW > 100) col->setMaximumWidth(maxW);

    if (!isSelf) {
        auto* senderLbl = new QLabel(sender.toUpper());
        senderLbl->setStyleSheet(
            "color: #334155; font-family: 'JetBrains Mono'; font-size: 9px; "
            "letter-spacing: 1.5px; background: transparent;"
        );
        colLay->addWidget(senderLbl, 0, Qt::AlignLeft);
    }

    auto* bubble = new QLabel(content.toHtmlEscaped().replace("\n", "<br>"));
    bubble->setTextFormat(Qt::RichText);
    bubble->setWordWrap(true);

    if (isSelf) {
        bubble->setStyleSheet(R"(
            QLabel {
                background: rgba(180,74,255,0.15); color: #e2e8f0;
                border-radius: 12px; padding: 8px 12px;
                font-size: 13px; line-height: 1.5;
            }
        )");
    } else {
        bool isSystem = (sender == "SYSTEM");
        bubble->setStyleSheet(isSystem
            ? R"(QLabel {
                background: rgba(255,255,255,0.02); color: #334155;
                border-radius: 12px; padding: 8px 12px;
                font-family: 'JetBrains Mono'; font-size: 10px; font-style: italic;
              })"
            : R"(QLabel {
                background: rgba(255,255,255,0.05); color: #94a3b8;
                border-radius: 12px; padding: 8px 12px;
                font-size: 13px; line-height: 1.5;
              })"
        );
    }

    colLay->addWidget(bubble);

    if (isSelf) {
        rowLay->addStretch();
        rowLay->addWidget(col);
    } else {
        rowLay->addWidget(col);
        rowLay->addStretch();
    }

    // Insert before the trailing stretch
    int insertPos = m_bubblesLayout->count() - 1;
    m_bubblesLayout->insertWidget(insertPos, row);

    scrollToBottom();
    return col;
}

void ChatPage::addBubbleWarning(QWidget* bubble, const QString& text) {
    auto* warn = new QLabel(text);
    warn->setWordWrap(true);
    warn->setStyleSheet("color: #ff6b6b; font-size: 10px; background: transparent;");
    if (auto* lay = qobject_cast<QVBoxLayout*>(bubble->layout())) lay->addWidget(warn);
}

void ChatPage::scrollToBottom() {
    QScrollBar* vsb = m_scrollArea->verticalScrollBar();
    vsb->setValue(vsb->maximum());
}
