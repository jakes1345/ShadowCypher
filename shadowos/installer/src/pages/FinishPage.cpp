#include "FinishPage.h"
#include "../theme.h"
#include <QApplication>
#include <QHBoxLayout>
#include <QLabel>
#include <QProcess>
#include <QPushButton>
#include <QVBoxLayout>

// The page's buttons show which of them has the keyboard, and Enter presses
// that one, as Space does.
static QPushButton* button(const QString& text, bool primary) {
    auto* b = new QPushButton(text);
    b->setCursor(Qt::PointingHandCursor);
    b->setMinimumWidth(170);
    b->setAutoDefault(true);
    b->setStyleSheet(primary
        ? QString("QPushButton { background:%1; border:2px solid %1; border-radius:8px;"
                  " padding:10px 26px; color:#060C14; font-size:14px; font-weight:700; }"
                  "QPushButton:hover { background:%2; border-color:%2; }"
                  "QPushButton:focus { border-color:%3; }").arg(Theme::ACCENT, Theme::ACCENT2, Theme::TEXT_PRI)
        : QString("QPushButton { background:transparent; border:2px solid %1; border-radius:8px;"
                  " padding:10px 26px; color:%1; font-size:14px; }"
                  "QPushButton:hover { background:rgba(255,255,255,0.05); }"
                  "QPushButton:focus { border-color:%2; color:%2; }").arg(Theme::TEXT_SEC, Theme::TEXT_PRI));
    return b;
}

FinishPage::FinishPage(bool success, bool encrypted, const QString& error, QWidget* parent)
    : QWidget(parent)
{
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(48, 48, 48, 48);
    lay->setSpacing(18);
    lay->addStretch();

    auto* mark = new QLabel(success ? "✓" : "✗");
    mark->setAlignment(Qt::AlignCenter);
    mark->setStyleSheet(QString("font-size:56px;color:%1;").arg(success ? Theme::ACCENT : Theme::DANGER));

    auto* title = new QLabel(success ? "ShadowOS is installed" : "The installation did not finish");
    title->setAlignment(Qt::AlignCenter);
    title->setWordWrap(true);
    title->setStyleSheet("font-size:30px;font-weight:900;color:#E6EDF3;");

    QString text;
    if (success) {
        text = "Restart, and take the installation medium out when the screen goes dark.";
        if (encrypted) {
            text += "\nThe computer will ask for your disk passphrase first, then for your account password.";
        }
        text += "\nIf the firmware has Secure Boot on, turn it off before the first start.";
    } else {
        text = error + "\n\nThe full record is in /var/log/shadowos-install.log. "
               "The disk you chose may be partly written; no other disk was touched. "
               "You can close this window and start the installer again.";
    }
    auto* sub = new QLabel(text);
    sub->setAlignment(Qt::AlignCenter);
    sub->setWordWrap(true);
    sub->setTextInteractionFlags(Qt::TextSelectableByMouse);
    sub->setStyleSheet(QString("font-size:13px;color:%1;").arg(Theme::TEXT_SEC));

    auto* btnRow = new QHBoxLayout;
    btnRow->addStretch();
    auto* quit = button("Close", !success);
    connect(quit, &QPushButton::clicked, qApp, &QApplication::quit);
    btnRow->addWidget(quit);
    QPushButton* restart = nullptr;
    if (success) {
        restart = button("Restart now", true);
        connect(restart, &QPushButton::clicked, [] {
            QProcess::startDetached("systemctl", {"reboot"});
        });
        btnRow->addSpacing(12);
        btnRow->addWidget(restart);
    }
    btnRow->addStretch();

    lay->addWidget(mark);
    lay->addWidget(title);
    lay->addWidget(sub);
    lay->addSpacing(8);
    lay->addLayout(btnRow);
    lay->addStretch();

    // The keyboard starts on the button to restart with, which is what comes
    // next; Tab goes on to the other.
    if (restart) setTabOrder(restart, quit);
}
