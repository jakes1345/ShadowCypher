#include "FinishPage.h"
#include "../theme.h"
#include <QApplication>
#include <QHBoxLayout>
#include <QLabel>
#include <QProcess>
#include <QPushButton>
#include <QVBoxLayout>

static QPushButton* button(const QString& text, bool primary) {
    auto* b = new QPushButton(text);
    b->setCursor(Qt::PointingHandCursor);
    b->setMinimumWidth(170);
    b->setStyleSheet(primary
        ? QString("QPushButton { background:%1; border:none; border-radius:8px;"
                  " padding:12px 28px; color:#060C14; font-size:14px; font-weight:700; }"
                  "QPushButton:hover { background:%2; }").arg(Theme::ACCENT, Theme::ACCENT2)
        : QString("QPushButton { background:transparent; border:1px solid %1; border-radius:8px;"
                  " padding:12px 28px; color:%1; font-size:14px; }"
                  "QPushButton:hover { background:rgba(255,255,255,0.05); }").arg(Theme::TEXT_SEC));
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
    if (success) {
        auto* restart = button("Restart now", true);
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
}
