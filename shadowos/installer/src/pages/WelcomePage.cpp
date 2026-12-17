#include "WelcomePage.h"
#include "../theme.h"
#include "../ui.h"
#include <QGridLayout>
#include <QLabel>
#include <QVBoxLayout>

WelcomePage::WelcomePage(QWidget* parent) : QWidget(parent) {
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(48, 40, 48, 40);
    lay->setSpacing(16);

    Ui::addHeader(lay, "WELCOME", "Install ShadowOS",
        "This puts the system you are running right now onto a disk in this computer. "
        "It needs no network connection: everything comes from the medium you started from.");

    struct Fact { const char* name; const char* text; };
    static const Fact facts[] = {
        {"One disk, erased completely",
         "You pick the disk in a moment. Everything on it is deleted; no other disk is touched."},
        {"Encrypted unless you say no",
         "The system partition is encrypted with LUKS2. You type the passphrase each time the computer starts."},
        {"Your own account",
         "The live session's account, its password and the automatic login stay behind. You create the account that goes on the disk."},
        {"Starts on BIOS and UEFI",
         "With Secure Boot on, the first start is refused: turn it off in the firmware, or sign the system with your own keys afterwards (shadowos-secureboot)."},
    };

    auto* grid = new QGridLayout;
    grid->setSpacing(12);
    int i = 0;
    for (const Fact& f : facts) {
        auto* card = new QWidget;
        card->setObjectName("fact");
        card->setStyleSheet(QString(
            "QWidget#fact { background:%1; border:1px solid %2; border-radius:10px; }"
        ).arg(Theme::BG_SURFACE, Theme::BORDER));
        auto* cl = new QVBoxLayout(card);
        cl->setContentsMargins(16, 14, 16, 14);
        cl->setSpacing(6);
        auto* name = new QLabel(f.name);
        name->setWordWrap(true);
        name->setStyleSheet("font-size:13px;font-weight:700;color:#E6EDF3;background:transparent;");
        auto* text = new QLabel(f.text);
        text->setWordWrap(true);
        text->setStyleSheet(QString("font-size:12px;color:%1;background:transparent;").arg(Theme::TEXT_SEC));
        cl->addWidget(name);
        cl->addWidget(text);
        cl->addStretch();
        grid->addWidget(card, i / 2, i % 2);
        ++i;
    }
    grid->setColumnStretch(0, 1);
    grid->setColumnStretch(1, 1);

    lay->addLayout(grid);
    lay->addWidget(Ui::caution(
        "Before you go on: copy anything you still need off the disk you are going to install to."));
    lay->addStretch();
}
