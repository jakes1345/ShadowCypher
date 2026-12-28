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
#include "../api/ApiClient.h"
#include "../chat/ChatCrypto.h"

// ── Room password ────────────────────────────────────────────────────────────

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
    const bool on = !m_roomKey.isEmpty();
    m_encLabel->setText(on ? "END-TO-END ENCRYPTED" : "NOT ENCRYPTED");
    m_encLabel->setStyleSheet(on
        ? "color: #00ff9d; font-family: 'JetBrains Mono'; font-size: 9px; letter-spacing: 1.5px; "
          "border: 1px solid rgba(0,255,157,0.25); border-radius: 3px; padding: 2px 6px;"
        : "color: #ffb84d; font-family: 'JetBrains Mono'; font-size: 9px; letter-spacing: 1.5px; "
          "border: 1px solid rgba(255,184,77,0.35); border-radius: 3px; padding: 2px 6px;");
    m_encNotice->setText(on
        ? "Messages you send are encrypted with the room password (AES-256-GCM) before they leave this "
          "computer. Only people who entered the same password, here or on the web, can read them."
        : "Messages in this room are not end-to-end encrypted: the server can read what you send. "
          "Enter the room password to encrypt your messages and read encrypted ones.");
    m_encNotice->setStyleSheet(on
        ? "color: #10b981; font-size: 11px;"
        : "color: #ffb84d; font-size: 11px;");
    m_passInput->setVisible(!on);
    m_unlockBtn->setText(on ? "FORGET PASSWORD" : "SET PASSWORD");
    m_msgInput->setPlaceholderText(on ? "Type a message… (encrypted)" : "Type a message… (NOT encrypted)");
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

    // Our own user id, to tell our messages (echoed back by the server) from others'.
    ApiClient::instance()->get("/v1/me", this, [this](bool ok, QJsonDocument doc, int) {
        if (ok) m_myUserId = doc.object().value("id").toString();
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

    m_encLabel = new QLabel;
    header->addWidget(m_encLabel);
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
    connectWebSocket();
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
    appendBubble("SYSTEM",
        "Connected to #" + m_currentRoom
        + (m_roomKey.isEmpty() ? " — not end-to-end encrypted" : " — end-to-end encrypted with the room password")
        + (m_torEnabled ? " · Tor routing active" : ""),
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

    QString content = text;
    if (!m_roomKey.isEmpty()) {
        const auto sealed = chatcrypto::encrypt(m_roomKey, text);
        if (!sealed) {
            // Never send in the clear when the user asked for encryption.
            appendBubble("SYSTEM", "Encryption failed, so the message was not sent.", false);
            return;
        }
        content = *sealed;
    }
    if (content.size() > 2000) {
        appendBubble("SYSTEM", "Message too long (the server takes up to 2000 characters, "
                               "encryption included).", false);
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
    if (chatcrypto::isIdentityEncrypted(content)) {
        text = "[end-to-end encrypted — open this conversation on shadowcypher.site to read it]";
        label += " · end-to-end encrypted";
    } else if (chatcrypto::isEncrypted(content)) {
        if (m_roomKey.isEmpty())
            text = "[encrypted — enter the room password to read]";
        else
            text = chatcrypto::decrypt(m_roomKey, content)
                       .value_or("[encrypted — wrong room password, or the message is damaged]");
    } else {
        text = content;
        if (!m_roomKey.isEmpty()) label += " · not encrypted";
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
            text = "Not sent: this conversation is end-to-end encrypted, and only the web app holds the key "
                   "to encrypt for it. Send from shadowcypher.site.";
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

void ChatPage::appendBubble(const QString& sender, const QString& content, bool isSelf) {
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
}

void ChatPage::scrollToBottom() {
    QScrollBar* vsb = m_scrollArea->verticalScrollBar();
    vsb->setValue(vsb->maximum());
}
