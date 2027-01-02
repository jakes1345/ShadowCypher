#include "Guide.h"
#include <QCloseEvent>
#include <QElapsedTimer>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QKeyEvent>
#include <QScreen>
#include <QScrollArea>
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
    addOpening();
    addWindows();
    addInternet();
    addModes();
    addLast();

    // Asked only while the page about the network is open.
    m_ask.setInterval(4000);
    connect(&m_ask, &QTimer::timeout, this, &Guide::askNetwork);
    connect(&m_nmcli, &QProcess::finished, this, [this] {
        bool online = false;
        m_network->setText(Machine::network(QString::fromUtf8(m_nmcli.readAllStandardOutput()), &online));
        m_network->setStyleSheet(QString("background:transparent;font-size:16px;font-weight:700;color:%1;")
                                 .arg(online ? Theme::SUCCESS : Theme::WARNING));
    });
    connect(&m_nmcli, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) m_network->setText("ShadowOS cannot tell whether you are connected.");
    });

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
        m_ask.start();
    } else {
        m_ask.stop();
    }
    showMode();
}

Guide::~Guide() {
    m_nmcli.disconnect(this);
    m_switch.disconnect(this);
    if (m_nmcli.state() == QProcess::NotRunning) return;
    m_nmcli.kill();
    m_nmcli.waitForFinished(1000);
}

void Guide::closeEvent(QCloseEvent* event) {
    // Not when the session ends under it: that is nobody's choice.
    m_closed = !qApp->isSavingSession();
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
    auto* state = new QVBoxLayout;
    m_network = body("Looking…");
    state->addWidget(m_network);
    lay->addWidget(card(state));
    auto* row = new QHBoxLayout;
    auto* choose = button("Choose a Wi-Fi network", false);
    connect(choose, &QPushButton::clicked, this, [this] {
        start({"shadow-term", "--title", "nmtui", "-e", "nmtui", "connect"}, "The list of networks");
    });
    row->addWidget(choose);
    row->addStretch();
    lay->addLayout(row);
    lay->addWidget(quiet("In the list that opens, go to your network with the arrow keys and press Enter. Later you "
                         "find it again under the network icon at the right end of the bar on top."));
    lay->addStretch();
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
        connect(change, &QPushButton::clicked, this, [this, mode] { switchMode(mode); });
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
        // 126 and 127 are pkexec's: the password box was closed, or was wrong.
        if (status == 0)                        m_mode_said->setText("Done.");
        else if (status == 126 || status == 127) m_mode_said->setText("Nothing was changed, because no password was accepted.");
        else m_mode_said->setText("That did not work: " +
                                  QString::fromUtf8(m_switch.readAllStandardError()).trimmed().right(300));
    });
    connect(&m_switch, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart) return;
        showMode();
        m_mode_said->setText("The mode cannot be changed from here: pkexec is not installed.");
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

void Guide::switchMode(const QString& mode) {
    if (m_switch.state() != QProcess::NotRunning) return;
    for (const ModeCard& c : m_modes) c.button->setEnabled(false);
    const QString password = Machine::livePassword();
    m_mode_said->setText(password.isEmpty() ? QString("Type your password in the box that opens.")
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
