#include "Installer.h"
#include "theme.h"
#include <QCloseEvent>
#include <QComboBox>
#include <QFrame>
#include <QGuiApplication>
#include <QHBoxLayout>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QMessageBox>
#include <QScreen>
#include <QScrollArea>
#include <QVBoxLayout>

static const QStringList STEP_LABELS = {
    "Welcome",
    "Keyboard and region",
    "Disk",
    "Encryption",
    "Your account",
    "Review",
    "Installing",
};

Installer::Installer(QWidget* parent)
    : QMainWindow(parent)
{
    setWindowTitle("Install ShadowOS");
    setMinimumSize(720, 520);
    // As large as designed where the screen allows, smaller where it does not.
    QSize size(Theme::WIN_W, Theme::WIN_H);
    if (const QScreen* screen = QGuiApplication::primaryScreen()) {
        const QSize room = screen->availableGeometry().size() - QSize(80, 80);
        size = size.boundedTo(room).expandedTo(minimumSize());
    }
    resize(size);

    auto* central = new QWidget;
    setCentralWidget(central);
    auto* rootLay = new QHBoxLayout(central);
    rootLay->setContentsMargins(0, 0, 0, 0);
    rootLay->setSpacing(0);
    rootLay->addWidget(buildSidebar());

    auto* rightBox = new QWidget;
    auto* rightLay = new QVBoxLayout(rightBox);
    rightLay->setContentsMargins(0, 0, 0, 0);
    rightLay->setSpacing(0);

    m_stack   = new QStackedWidget;
    m_welcome = new WelcomePage;
    m_region  = new RegionPage(&m_state);
    m_disk    = new DiskPage(&m_state);
    m_encrypt = new EncryptPage(&m_state);
    m_user    = new UserPage(&m_state);
    m_summary = new SummaryPage(&m_state);
    m_install = new InstallPage(&m_state);
    addPage(m_welcome);
    addPage(m_region);
    addPage(m_disk);
    addPage(m_encrypt);
    addPage(m_user);
    addPage(m_summary);
    addPage(m_install);

    connect(m_install, &InstallPage::finished, this, &Installer::onInstallFinished);

    m_navBar = new QWidget;
    m_navBar->setObjectName("nav");
    m_navBar->setFixedHeight(64);
    m_navBar->setStyleSheet(QString("QWidget#nav { background:%1; border-top:1px solid %2; }")
                            .arg(Theme::BG_SURFACE, Theme::BORDER_DIM));
    auto* navLay = new QHBoxLayout(m_navBar);
    navLay->setContentsMargins(32, 0, 32, 0);

    m_btnBack = new QPushButton("&Back");
    m_btnBack->setCursor(Qt::PointingHandCursor);
    m_btnBack->setStyleSheet(QString(
        "QPushButton { background:transparent; border:1px solid %1;"
        " border-radius:8px; padding:9px 24px; color:%1; font-size:13px; font-weight:600; }"
        "QPushButton:hover { background:rgba(255,255,255,0.05); }"
        "QPushButton:focus { border-color:%3; color:%3; }"
        "QPushButton:disabled { color:%2; border-color:%2; }"
    ).arg(Theme::TEXT_SEC, Theme::TEXT_DIM, Theme::ACCENT));
    connect(m_btnBack, &QPushButton::clicked, this, &Installer::back);

    m_btnNext = new QPushButton("&Next");
    m_btnNext->setCursor(Qt::PointingHandCursor);
    connect(m_btnNext, &QPushButton::clicked, this, &Installer::next);

    navLay->addWidget(m_btnBack);
    navLay->addStretch();
    navLay->addWidget(m_btnNext);

    rightLay->addWidget(m_stack, 1);
    rightLay->addWidget(m_navBar);
    rootLay->addWidget(rightBox, 1);

    setStyleSheet(Theme::appStyleSheet());
    goTo(Welcome);
}

// Each page scrolls on its own, so nothing is cut off in a small window.
void Installer::addPage(QWidget* page) {
    auto* scroll = new QScrollArea;
    scroll->setWidgetResizable(true);
    scroll->setFrameShape(QFrame::NoFrame);
    scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    scroll->setWidget(page);
    m_stack->addWidget(scroll);
}

QWidget* Installer::buildSidebar() {
    auto* bar = new QWidget;
    bar->setObjectName("sidebar");
    bar->setFixedWidth(Theme::SIDEBAR_W);
    bar->setStyleSheet(QString("QWidget#sidebar { background:%1; border-right:1px solid %2; }")
                       .arg(Theme::BG_SURFACE, Theme::BORDER_DIM));

    auto* lay = new QVBoxLayout(bar);
    lay->setContentsMargins(0, 32, 0, 24);
    lay->setSpacing(0);

    auto* logoArea = new QWidget;
    logoArea->setStyleSheet("background:transparent;");
    auto* logoLay  = new QVBoxLayout(logoArea);
    logoLay->setContentsMargins(20, 0, 20, 24);
    logoLay->setSpacing(2);
    auto* logoBrand = new QLabel("SHADOWOS");
    logoBrand->setStyleSheet(QString("font-size:11px;font-weight:900;letter-spacing:4px;color:%1;"
                                     "font-family:'JetBrains Mono',monospace;").arg(Theme::ACCENT));
    auto* logoSub = new QLabel("INSTALLER");
    logoSub->setStyleSheet(QString("font-size:9px;letter-spacing:3px;color:%1;").arg(Theme::TEXT_SEC));
    logoLay->addWidget(logoBrand);
    logoLay->addWidget(logoSub);
    lay->addWidget(logoArea);

    auto* sep = new QFrame;
    sep->setFrameShape(QFrame::HLine);
    sep->setStyleSheet(QString("border: none; border-top: 1px solid %1;").arg(Theme::BORDER_DIM));
    lay->addWidget(sep);
    lay->addSpacing(16);

    m_steps = new QListWidget;
    m_steps->setStyleSheet(QString(
        "QListWidget { background:transparent; border:none; outline:none; }"
        "QListWidget::item { color:%1; font-size:12px; font-weight:500;"
        " padding:10px 20px; border:none; border-left:3px solid transparent; }"
        "QListWidget::item:selected { background:rgba(0,224,164,0.08);"
        " color:#E6EDF3; border-left:3px solid %2; font-weight:700; }"
    ).arg(Theme::TEXT_SEC, Theme::ACCENT));
    // Shows where you are; the Back and Next buttons do the moving.
    m_steps->setFocusPolicy(Qt::NoFocus);
    m_steps->setAttribute(Qt::WA_TransparentForMouseEvents);
    m_steps->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    for (const auto& label : STEP_LABELS) m_steps->addItem(label);
    lay->addWidget(m_steps, 1);

    return bar;
}

void Installer::goTo(int index) {
    m_current = index;
    m_stack->setCurrentIndex(index);
    m_steps->setCurrentRow(index);

    const bool choosing = index < Install;
    m_navBar->setVisible(choosing);
    m_btnBack->setEnabled(index > Welcome && choosing);

    const bool lastStep = index == Summary;
    m_btnNext->setText(lastStep ? "Erase the disk and install" : "&Next");
    // The button that erases a disk is red; the others are the accent colour.
    m_btnNext->setStyleSheet(QString(
        "QPushButton { background:%1; border:2px solid %1; border-radius:8px;"
        " padding:7px 26px; color:#060C14; font-size:13px; font-weight:700; }"
        "QPushButton:hover { background:%2; border-color:%2; }"
        "QPushButton:focus { border-color:%3; }"
    ).arg(lastStep ? Theme::DANGER : Theme::ACCENT, lastStep ? "#FCA5A5" : Theme::ACCENT2, Theme::TEXT_PRI));

    // Each page starts in its first field to type in or choose from, or failing
    // that its first control, so the keyboard alone gets through. The last one
    // starts with the focus on nothing: the button that was just pressed to
    // get here must not be the one a second press of the same key erases the
    // disk with.
    QWidget* page = m_stack->currentWidget();
    QWidget* first = nullptr;
    if (!lastStep) {
        for (QWidget* w = page->nextInFocusChain(); w && w != page; w = w->nextInFocusChain()) {
            if (!page->isAncestorOf(w) || !w->isEnabled() || !w->isVisibleTo(page)
                || !(w->focusPolicy() & Qt::TabFocus)) continue;
            if (qobject_cast<QLineEdit*>(w) || qobject_cast<QComboBox*>(w)) {
                first = w;
                break;
            }
            if (!first) first = w;
        }
    }
    if (first) first->setFocus(Qt::TabFocusReason);
    else page->setFocus();
}

// Enter moves on, as it does in any form, on every page but the last: erasing
// the disk takes a click, or a deliberate Tab to the button and a space.
void Installer::keyPressEvent(QKeyEvent* event) {
    const bool enter = event->key() == Qt::Key_Return || event->key() == Qt::Key_Enter;
    if (enter && m_current < Summary) {
        if (focusWidget() == m_btnBack) back();
        else next();
        event->accept();
        return;
    }
    QMainWindow::keyPressEvent(event);
}

bool Installer::validateCurrent() {
    switch (m_current) {
    case Region:  return m_region->validate();
    case Disk:    return m_disk->validate();
    case Encrypt: return m_encrypt->validate();
    case User:    return m_user->validate();
    default:      return true;
    }
}

void Installer::saveCurrent() {
    switch (m_current) {
    case Region:  m_region->save();  m_encrypt->refresh(); break;
    case Encrypt: m_encrypt->save(); break;
    case User:    m_user->save();    break;
    default: break;
    }
}

void Installer::next() {
    if (!validateCurrent()) return;
    saveCurrent();

    if (m_current == Summary) {
        m_encrypted = m_state.encrypt;
        goTo(Install);
        m_install->begin();
        // The backend has the passwords now; nothing here needs them again.
        m_encrypt->forget();
        m_user->forget();
        return;
    }
    if (m_current == Disk - 1) m_disk->refresh();
    if (m_current == Summary - 1) m_summary->refresh();
    goTo(m_current + 1);
}

void Installer::back() {
    if (m_current > Welcome && m_current < Install) goTo(m_current - 1);
}

void Installer::onInstallFinished(bool success, const QString& error) {
    auto* finish = new FinishPage(success, m_encrypted, error);
    addPage(finish);
    m_steps->addItem(success ? "Done" : "Not finished");
    goTo(m_stack->count() - 1);
}

// Closing the window while the disk is being written would leave it half done.
void Installer::closeEvent(QCloseEvent* event) {
    if (m_install->running()) {
        QMessageBox::information(this, "Install ShadowOS",
            "The installation is still running. Wait for it to finish; stopping now would leave "
            "the disk half written.");
        event->ignore();
        return;
    }
    event->accept();
}
