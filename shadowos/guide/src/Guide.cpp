#include "Guide.h"
#include <QCloseEvent>
#include <QElapsedTimer>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QKeyEvent>
#include <QScreen>
#include <QScrollArea>
#include <QShortcut>
#include <QStandardPaths>
#include "Machine.h"
#include "theme.h"

namespace {

QLabel* label(const QString& text, const QString& style) {
    auto* lbl = new QLabel(text);
    lbl->setWordWrap(true);
    // Names of networks are shown in some of them: never as markup.
    lbl->setTextFormat(Qt::PlainText);
    lbl->setStyleSheet("background:transparent;" + style);
    return lbl;
}
QLabel* body(const QString& text)  { return label(text, QString("font-size:15px;color:%1;").arg(Theme::TEXT_PRI)); }
QLabel* quiet(const QString& text) { return label(text, QString("font-size:13px;color:%1;").arg(Theme::TEXT_SEC)); }

// A key as it looks on the keyboard.
QLabel* cap(const QString& text) {
    auto* lbl = new QLabel(text);
    lbl->setAlignment(Qt::AlignCenter);
    lbl->setMinimumWidth(36);
    lbl->setStyleSheet(QString(
        "background:%1;border:1px solid rgba(255,255,255,0.22);border-bottom:3px solid rgba(255,255,255,0.22);"
        "border-radius:6px;padding:5px 10px;font-size:14px;font-weight:700;color:%2;")
        .arg(Theme::BG_CARD, Theme::TEXT_PRI));
    return lbl;
}

QWidget* card(QLayout* inside) {
    auto* box = new QWidget;
    box->setObjectName("card");
    box->setStyleSheet(QString("QWidget#card { background:%1; border:1px solid %2; border-radius:10px; }")
                       .arg(Theme::BG_SURFACE, Theme::BORDER));
    inside->setContentsMargins(16, 12, 16, 12);
    box->setLayout(inside);
    return box;
}

QPushButton* button(const QString& text, bool main) {
    auto* btn = new QPushButton(text);
    btn->setCursor(Qt::PointingHandCursor);
    btn->setStyleSheet(main
        ? QString("QPushButton { background:%1; color:#04120D; border:2px solid %1; border-radius:8px;"
                  " padding:8px 22px; font-size:14px; font-weight:700; }"
                  "QPushButton:hover, QPushButton:focus { border-color:#E6EDF3; }").arg(Theme::ACCENT)
        : QString("QPushButton { background:transparent; color:%1; border:1px solid %2; border-radius:8px;"
                  " padding:8px 18px; font-size:14px; }"
                  "QPushButton:hover, QPushButton:focus { border-color:%3; color:%3; }"
                  "QPushButton:disabled { color:%4; border-color:%4; }")
              .arg(Theme::TEXT_PRI, Theme::TEXT_SEC, Theme::ACCENT, Theme::TEXT_DIM));
    return btn;
}

} // namespace

Guide::Guide(QWidget* parent) : QMainWindow(parent) {
    setWindowTitle("How to use ShadowOS");
    setMinimumSize(600, 440);
    QSize size(860, 640);
    if (const QScreen* screen = QGuiApplication::primaryScreen())
        size = size.boundedTo(screen->availableGeometry().size() - QSize(60, 60)).expandedTo(minimumSize());
    resize(size);
    setStyleSheet(Theme::appStyleSheet());

    auto* central = new QWidget;
    auto* root = new QVBoxLayout(central);
    root->setContentsMargins(0, 0, 0, 0);
    root->setSpacing(0);
    setCentralWidget(central);

    m_stack = new QStackedWidget;
    root->addWidget(m_stack, 1);

    m_trouble = label("", QString("font-size:13px;color:%1;padding:0 40px 10px 40px;").arg(Theme::WARNING));
    m_trouble->hide();
    root->addWidget(m_trouble);

    auto* bar = new QWidget;
    bar->setObjectName("bar");
    bar->setStyleSheet(QString("QWidget#bar { background:%1; border-top:1px solid %2; }")
                       .arg(Theme::BG_SURFACE, Theme::BORDER_DIM));
    auto* row = new QHBoxLayout(bar);
    row->setContentsMargins(40, 14, 40, 14);
    m_back = button("Back", false);
    m_progress = quiet("");
    m_progress->setAlignment(Qt::AlignCenter);
    m_next = button("Next", true);
    row->addWidget(m_back);
    row->addWidget(m_progress, 1);
    row->addWidget(m_next);
    root->addWidget(bar);

    connect(m_back, &QPushButton::clicked, this, [this] { goTo(m_stack->currentIndex() - 1); });
    connect(m_next, &QPushButton::clicked, this, [this] {
        if (m_stack->currentIndex() + 1 == m_stack->count()) close();
        else goTo(m_stack->currentIndex() + 1);
    });

    addWelcome();
    addInternet();
    addOpening();
    addWindows();
    addModes();
    addLast();

    // Asked only while the page about the network is open.
    m_ask.setInterval(4000);
    connect(&m_ask, &QTimer::timeout, this, &Guide::askNetwork);
    connect(&m_ask, &QTimer::timeout, this, &Guide::askTor);
    connect(&m_nmcli, &QProcess::finished, this, [this] {
        bool online = false;
        m_network->setText(Machine::network(QString::fromUtf8(m_nmcli.readAllStandardOutput()), &online));
        m_network->setStyleSheet(QString("background:transparent;font-size:16px;font-weight:700;color:%1;")
                                 .arg(online ? Theme::SUCCESS : Theme::WARNING));
    });
    connect(&m_nmcli, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) m_network->setText("ShadowOS cannot tell whether you are connected.");
    });

    // Enter presses the button that has the focus, which outside a dialog Qt
    // leaves to the space bar.
    for (const auto key : {Qt::Key_Return, Qt::Key_Enter})
        connect(new QShortcut(key, this), &QShortcut::activated, this, [this] {
            if (auto* focused = qobject_cast<QPushButton*>(focusWidget())) focused->click();
        });

    askTor();
    goTo(0);
}

void Guide::goTo(int page) {
    page = qBound(0, page, m_stack->count() - 1);
    m_stack->setCurrentIndex(page);
    m_trouble->hide();
    m_back->setEnabled(page > 0);
    m_next->setText(page + 1 == m_stack->count() ? "Start using ShadowOS" : "Next");
    m_progress->setText(QString("%1 of %2").arg(page + 1).arg(m_stack->count()));
    m_next->setFocus();
    if (page == m_internet) {
        askNetwork();
        askTor();
        m_ask.start();
    } else {
        m_ask.stop();
    }
    showMode();
}

Guide::~Guide() {
    for (QProcess* p : {&m_nmcli, &m_tor_ask, &m_switch, &m_connect}) p->disconnect(this);
    // These two only ask. The other two are not stopped half way: see closeEvent.
    for (QProcess* p : {&m_nmcli, &m_tor_ask}) {
        if (p->state() == QProcess::NotRunning) continue;
        p->kill();
        p->waitForFinished(1000);
    }
}

void Guide::closeEvent(QCloseEvent* event) {
    // Not when the session ends under it: that is nobody's choice.
    m_closed = !qApp->isSavingSession();
    // A change that is under way is seen to its end, out of sight: a mode that is
    // switched on by half helps nobody.
    for (QProcess* p : {&m_switch, &m_connect}) {
        if (p->state() == QProcess::NotRunning) continue;
        QGuiApplication::setQuitOnLastWindowClosed(false);
        connect(p, &QProcess::finished, qApp, &QCoreApplication::quit);
    }
    event->accept();
}

void Guide::keyPressEvent(QKeyEvent* event) {
    if (event->key() == Qt::Key_Right)     goTo(m_stack->currentIndex() + 1);
    else if (event->key() == Qt::Key_Left) goTo(m_stack->currentIndex() - 1);
    else QMainWindow::keyPressEvent(event);
}

// A page with its title on top. Each scrolls on its own, so that nothing is cut
// off on a small screen.
QVBoxLayout* Guide::page(const QString& title, const QString& text) {
    auto* inside = new QWidget;
    auto* lay = new QVBoxLayout(inside);
    lay->setContentsMargins(40, 32, 40, 20);
    lay->setSpacing(12);
    lay->addWidget(label(title, "font-size:27px;font-weight:800;"));
    lay->addWidget(body(text));
    lay->addSpacing(4);
    auto* scroll = new QScrollArea;
    scroll->setWidgetResizable(true);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setFocusPolicy(Qt::NoFocus);
    scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    scroll->setWidget(inside);
    m_stack->addWidget(scroll);
    return lay;
}

void Guide::addWelcome() {
    auto* lay = page("Welcome to ShadowOS",
        "This takes about two minutes, and you can open it again whenever you like.");
    if (Machine::live()) {
        auto* kept = new QVBoxLayout;
        kept->addWidget(label("You are running from the stick", "font-size:16px;font-weight:700;"));
        kept->addWidget(quiet("Nothing you do here is kept. Files, settings and passwords are gone once the computer "
                              "is off, and the system on your own disk stays as it is. Leave the stick in: pulling "
                              "it out wipes the memory and switches the computer off."));
        lay->addWidget(card(kept));
    }
    const QString password = Machine::livePassword();
    if (!password.isEmpty()) {
        auto* secret = new QVBoxLayout;
        secret->addWidget(label("Your password until you switch off", "font-size:16px;font-weight:700;"));
        auto* shown = label(password, QString("font-size:26px;font-weight:800;letter-spacing:2px;color:%1;"
                                              "font-family:'JetBrainsMono Nerd Font',monospace;").arg(Theme::ACCENT));
        shown->setTextInteractionFlags(Qt::TextSelectableByMouse);
        secret->addWidget(shown);
        secret->addWidget(quiet("ShadowOS asks for it when you unlock the screen or change something important. "
                                "Write it down. Each start makes up a new one."));
        lay->addWidget(card(secret));
    }
    lay->addWidget(body("ShadowOS has no icons on the desktop. You open everything with the Windows key: the one "
                        "with the Windows logo, next to Alt at the bottom left of the keyboard."));
    lay->addStretch();
}

QWidget* Guide::keyRow(const Key& key) {
    auto* row = new QHBoxLayout;
    row->setSpacing(8);
    row->addWidget(cap("Windows"));
    row->addWidget(quiet("+"));
    auto* press = cap(key.press);
    press->setFixedWidth(72);
    row->addWidget(press);
    row->addSpacing(10);
    auto* words = new QVBoxLayout;
    words->setSpacing(1);
    words->addWidget(label(key.title, "font-size:15px;font-weight:700;"));
    if (!key.text.isEmpty()) words->addWidget(quiet(key.text));
    row->addLayout(words, 1);
    if (!key.run.isEmpty()) {
        auto* open = button("Try it", false);
        connect(open, &QPushButton::clicked, this, [this, key] { start(key.run, key.title); });
        row->addWidget(open);
    }
    QWidget* box = card(row);
    row->setContentsMargins(14, 9, 14, 9);
    return box;
}

void Guide::addOpening() {
    auto* lay = page("Opening things",
        "Hold the Windows key and press one more. Press them now, or click Try it.");
    lay->setSpacing(8);
    for (const Key& key : openingKeys()) lay->addWidget(keyRow(key));
    lay->addWidget(quiet("With the mouse: the icon at the left end of the bar on top opens your apps too."));
    lay->addStretch();
}

void Guide::addWindows() {
    auto* lay = page("Getting around",
        "Windows place themselves side by side. You rarely have to move one.");
    lay->setSpacing(8);
    for (const Key& key : windowKeys()) lay->addWidget(keyRow(key));
    lay->addWidget(quiet("There are several desktops: Windows + 1, 2, 3 and so on go to one of them. To move a "
                         "window by hand, hold the Windows key and drag it."));
    lay->addStretch();
}

void Guide::addInternet() {
    m_internet = m_stack->count();
    auto* lay = page("Going online", "ShadowOS uses a cable by itself. Wi-Fi you choose once.");
    lay->setSpacing(9);
    auto* state = new QHBoxLayout;
    m_network = body("Looking…");
    state->addWidget(m_network, 1);
    auto* choose = button("Choose a Wi-Fi network", false);
    connect(choose, &QPushButton::clicked, this, [this] {
        start({"shadow-term", "--title", "nmtui", "-e", "nmtui", "connect"}, "The list of networks");
    });
    state->addWidget(choose);
    lay->addWidget(card(state));
    m_by_itself = quiet("In the list that opens, go to your network with the arrow keys and press Enter. Later you "
                        "find it again under the network icon at the right end of the bar on top.");
    lay->addWidget(m_by_itself);

    // Where everything goes through Tor: how far it is, and while it is not
    // there, the ways to go.
    m_private = new QWidget;
    auto* tor = new QVBoxLayout(m_private);
    tor->setContentsMargins(0, 8, 0, 0);
    tor->setSpacing(9);
    m_tor = label("", "font-size:18px;font-weight:700;");
    tor->addWidget(m_tor);
    m_tor_bar = new QProgressBar;
    m_tor_bar->setRange(0, 100);
    m_tor_bar->setTextVisible(false);
    m_tor_bar->setFixedHeight(8);
    m_tor_bar->setStyleSheet(QString("QProgressBar { background:%1; border:0; border-radius:4px; }"
                                     "QProgressBar::chunk { background:%2; border-radius:4px; }")
                             .arg(Theme::BG_CARD, Theme::ACCENT));
    tor->addWidget(m_tor_bar);

    m_ways = new QWidget;
    auto* ways = new QVBoxLayout(m_ways);
    ways->setContentsMargins(0, 0, 0, 0);
    ways->setSpacing(8);
    struct Way { const char* name; const char* text; const char* press; const char* how; };
    static const Way all[] = {
        {"Through Tor", "Websites do not see where you are. Whoever runs the network you are on can see that you "
                        "use Tor, but not what for.", "Connect", "--direct"},
        {"Through Tor, and hide that", "Harder to tell that you use Tor, and it works on networks that block it. "
                                       "Slower. No disguise is perfect.", "Connect hidden", "--hidden"},
        {"Without Tor", "The ordinary internet: websites see where you are, and the network sees which ones you "
                        "visit. Also for a Wi-Fi with a login page.", "Use no Tor", ""},
    };
    for (const Way& way : all) {
        auto* row = new QHBoxLayout;
        row->setSpacing(14);
        auto* words = new QVBoxLayout;
        words->setSpacing(1);
        words->addWidget(label(way.name, "font-size:15px;font-weight:700;"));
        words->addWidget(quiet(way.text));
        row->addLayout(words, 1);
        auto* go = button(way.press, false);
        const QString how = way.how;
        connect(go, &QPushButton::clicked, this, [this, how] {
            if (how.isEmpty()) switchMode("normal", m_tor_said);
            else connectTor(how);
        });
        row->addWidget(go);
        m_way_buttons.append(go);
        QWidget* box = card(row);
        row->setContentsMargins(14, 8, 14, 8);
        ways->addWidget(box);
    }
    tor->addWidget(m_ways);
    m_tor_said = quiet("");
    tor->addWidget(m_tor_said);
    lay->addWidget(m_private);
    lay->addStretch();

    connect(&m_tor_ask, &QProcess::finished, this, [this](int status) {
        if (status == 0 && m_connect.state() == QProcess::NotRunning)
            showTor(QString::fromUtf8(m_tor_ask.readAllStandardOutput()).trimmed());
    });
    connect(&m_connect, &QProcess::readyReadStandardOutput, this, [this] {
        while (m_connect.canReadLine()) {
            const int percent = Machine::torPercent(QString::fromUtf8(m_connect.readLine()).trimmed());
            if (percent < 0) continue;
            m_tor_bar->setValue(percent);
            m_tor->setText(QString("Connecting to Tor: %1%").arg(percent));
        }
    });
    connect(&m_connect, &QProcess::finished, this, [this](int status) {
        const QString said = QString::fromUtf8(m_connect.readAllStandardError()).trimmed();
        m_tor_said->clear();
        if (status == 0) {
            showTor("connected");
        } else if (status == 126 || status == 127) {
            m_tor_said->setText("Nothing was changed: this account may not connect this computer.");
            askTor();
        } else if (status == 1) {
            showTor("connecting");
            m_tor_said->setText("Tor has not connected yet. It keeps trying, and nothing leaves this computer until it "
                                "has. Is this computer on a network? If that network blocks Tor, hiding it may help.");
        } else {
            // What it says about the clock, or about something nobody foresaw.
            m_tor_said->setText(said.right(600));
            askTor();
        }
    });
    connect(&m_connect, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart) return;
        m_tor_said->setText("Tor cannot be started from here: pkexec is not installed.");
        askTor();
    });
}

void Guide::askTor() {
    const bool tor = Machine::throughTor();
    m_private->setVisible(tor);
    m_by_itself->setVisible(!tor);
    if (!tor || m_connect.state() != QProcess::NotRunning) return;
    // The mark is enough to go by while Tor waits. Past that, it is asked.
    if (Machine::torWaits()) showTor("waiting");
    else if (m_tor_ask.state() == QProcess::NotRunning) m_tor_ask.start("shadow-connect", {"--status"});
}

void Guide::connectTor(const QString& how) {
    if (m_connect.state() != QProcess::NotRunning) return;
    for (QPushButton* b : m_way_buttons) b->setEnabled(false);
    m_tor->setText("Connecting to Tor…");
    m_tor_bar->setValue(0);
    m_tor_bar->show();
    m_tor_said->setText(how == "--hidden" ? "This can take two or three minutes." : "This takes up to a minute.");
    // With its path: that is what the rule that lets it run without a password
    // names.
    const QString command = QStandardPaths::findExecutable("shadow-connect");
    m_connect.start("pkexec", {command.isEmpty() ? QString("shadow-connect") : command, how});
}

void Guide::showTor(const QString& state) {
    const bool connected = state == "connected", connecting = state == "connecting";
    const bool busy = m_switch.state() != QProcess::NotRunning;
    m_ways->setVisible(!connected);
    m_tor_bar->setVisible(connecting);
    for (QPushButton* b : m_way_buttons) b->setEnabled(!busy);
    m_tor->setStyleSheet(QString("background:transparent;font-size:18px;font-weight:700;color:%1;")
                         .arg(connected ? Theme::SUCCESS : Theme::TEXT_PRI));
    if (connected)       m_tor->setText("You are online, and everything goes through Tor.");
    else if (connecting) m_tor->setText("Connecting to Tor…");
    else if (state == "waiting") m_tor->setText("Nothing leaves this computer yet. How do you want to connect?");
    else m_tor->setText("Tor is not running, so nothing leaves this computer. How do you want to connect?");
    if (connected)
        m_tor_said->setText(QString("For websites use Tor Browser, Windows + Shift + B: in any other browser they can tell you "
                                    "apart from everybody else.%1 Pages load more slowly than you are used to.")
                            .arg(Machine::hasTorBrowser() ? "" : " It is downloaded the first time, about 150 MB."));
}

void Guide::addModes() {
    auto* lay = page("How private do you want to be?",
        "ShadowOS has modes. You can change at any time with Windows + M.");
    struct About { const char* mode; const char* name; const char* text; };
    static const About modes[] = {
        {"normal", "Normal", "For everyday use. Everything works, and websites see your address as on any computer."},
        {"privacy", "Privacy", "Everything goes through Tor, or not at all: websites do not see where you are. "
                               "Slower, and some websites refuse it."},
        {"ghost", "Ghost", "Privacy, and your files and the system's records stay in memory only. USB devices you "
                           "plug in later are refused, and Bluetooth and the webcam are off."},
    };
    for (const About& about : modes) {
        auto* row = new QHBoxLayout;
        row->setSpacing(14);
        auto* words = new QVBoxLayout;
        words->setSpacing(2);
        words->addWidget(label(about.name, "font-size:16px;font-weight:700;"));
        words->addWidget(quiet(about.text));
        row->addLayout(words, 1);
        auto* state = label("You are here", QString("font-size:13px;font-weight:700;color:%1;").arg(Theme::ACCENT));
        state->setWordWrap(false);
        row->addWidget(state);
        auto* change = button("Switch", false);
        const QString mode = about.mode;
        connect(change, &QPushButton::clicked, this, [this, mode] { switchMode(mode, m_mode_said); });
        row->addWidget(change);
        m_modes.append({mode, state, change});
        lay->addWidget(card(row));
    }
    const QString password = Machine::livePassword();
    m_mode_said = quiet(password.isEmpty() ? QString("Switching asks for your password.")
                                           : QString("Switching asks for your password: %1").arg(password));
    lay->addWidget(m_mode_said);
    lay->addStretch();

    connect(&m_switch, &QProcess::finished, this, [this](int status) {
        showMode();
        askTor();
        // 126 and 127 are pkexec's: the password box was closed, or was wrong.
        if (status == 0)                        m_said_in->setText("Done.");
        else if (status == 126 || status == 127) m_said_in->setText("Nothing was changed, because no password was accepted.");
        else m_said_in->setText("That did not work: " +
                                  QString::fromUtf8(m_switch.readAllStandardError()).trimmed().right(300));
    });
    connect(&m_switch, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart) return;
        showMode();
        m_said_in->setText("The mode cannot be changed from here: pkexec is not installed.");
    });
}

void Guide::addLast() {
    auto* lay = page("That is all you need", "The rest you find as you go.");
    auto* again = new QVBoxLayout;
    again->addWidget(label("Lost? Press Windows + F1", "font-size:18px;font-weight:700;"));
    again->addWidget(quiet("It opens this guide again. So does the question mark in the bar on top."));
    lay->addWidget(card(again));
    if (Machine::live()) {
        auto* install = new QVBoxLayout;
        install->addWidget(label("Want to keep it?", "font-size:16px;font-weight:700;"));
        install->addWidget(quiet("Install ShadowOS, in your apps, puts it on a disk of this computer. It erases the "
                                 "disk you choose and asks before it does. Until then, nothing on your disks changes."));
        lay->addWidget(card(install));
    }
    lay->addStretch();
}

void Guide::start(const QStringList& command, const QString& what) {
    m_trouble->hide();
    auto* process = new QProcess(this);
    process->setProcessChannelMode(QProcess::ForwardedChannels);
    const auto failed = [this, what, process] {
        m_trouble->setText(what + " did not open. That is a fault in ShadowOS, not something you did.");
        m_trouble->show();
        process->deleteLater();
    };
    connect(process, &QProcess::errorOccurred, this, [failed](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) failed();
    });
    // The pickers end with 1 when they are closed without a choice. 69 is how
    // shadow-term says that no terminal opens, 127 how the shell says there is
    // no such program, and that it says at once.
    QElapsedTimer since;
    since.start();
    connect(process, &QProcess::finished, this, [failed, process, since](int status) {
        if (status == 69 || (status == 127 && since.elapsed() < 3000)) failed();
        else process->deleteLater();
    });
    process->start(command.first(), command.mid(1));
}

void Guide::askNetwork() {
    if (m_nmcli.state() != QProcess::NotRunning) return;
    m_nmcli.start("nmcli", {"-t", "-f", "TYPE,STATE,CONNECTION", "device"});
}

void Guide::switchMode(const QString& mode, QLabel* said_in) {
    if (m_switch.state() != QProcess::NotRunning) return;
    m_said_in = said_in;
    for (const ModeCard& c : m_modes) c.button->setEnabled(false);
    for (QPushButton* b : m_way_buttons) b->setEnabled(false);
    const QString password = Machine::livePassword();
    m_said_in->setText(password.isEmpty() ? QString("Type your password in the box that opens.")
                                            : QString("Type %1 in the box that opens.").arg(password));
    // With its path: that is what the rule that lets it open a password box names.
    const QString command = QStandardPaths::findExecutable("shadow-mode");
    m_switch.start("pkexec", {command.isEmpty() ? QString("shadow-mode") : command, mode});
}

void Guide::showMode() {
    const QString now = Machine::mode();
    const bool busy = m_switch.state() != QProcess::NotRunning;
    for (const ModeCard& c : m_modes) {
        c.state->setVisible(c.mode == now);
        c.button->setVisible(c.mode != now);
        c.button->setEnabled(!busy);
    }
}
