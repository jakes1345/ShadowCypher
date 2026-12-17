#include "SummaryPage.h"
#include "../theme.h"
#include "../ui.h"
#include <QFrame>
#include <QHBoxLayout>
#include <QVBoxLayout>

static QWidget* summaryRow(const QString& key, QLabel*& valOut) {
    auto* box = new QWidget;
    box->setStyleSheet("background:transparent;");
    auto* lay = new QHBoxLayout(box);
    lay->setContentsMargins(16, 11, 16, 11);
    lay->setSpacing(0);

    auto* k = new QLabel(key);
    k->setStyleSheet(QString("font-size:12px;font-weight:600;color:%1;").arg(Theme::TEXT_SEC));
    k->setFixedWidth(150);

    valOut = new QLabel("—");
    valOut->setWordWrap(true);
    valOut->setStyleSheet("font-size:12px;color:#E6EDF3;");

    lay->addWidget(k);
    lay->addWidget(valOut, 1);
    return box;
}

SummaryPage::SummaryPage(InstallState* state, QWidget* parent)
    : QWidget(parent), m_state(state)
{
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(48, 40, 48, 40);
    lay->setSpacing(16);

    Ui::addHeader(lay, "STEP 5 — REVIEW", "Check before installing",
        "Nothing has been changed so far. Install erases the disk below and puts ShadowOS on it.");

    auto* card = new QWidget;
    card->setObjectName("summary");
    card->setStyleSheet(QString(
        "QWidget#summary { background:%1; border:1px solid %2; border-radius:12px; }"
    ).arg(Theme::BG_SURFACE, Theme::BORDER_DIM));
    auto* cl = new QVBoxLayout(card);
    cl->setContentsMargins(0, 4, 0, 4);
    cl->setSpacing(0);

    auto addSep = [&]() {
        auto* sep = new QFrame;
        sep->setFrameShape(QFrame::HLine);
        sep->setStyleSheet(QString("border: none; border-top: 1px solid %1;").arg(Theme::BORDER_DIM));
        cl->addWidget(sep);
    };

    cl->addWidget(summaryRow("Disk", m_disk));              addSep();
    cl->addWidget(summaryRow("Encryption", m_encrypt));     addSep();
    cl->addWidget(summaryRow("Account", m_user));           addSep();
    cl->addWidget(summaryRow("Computer name", m_host));     addSep();
    cl->addWidget(summaryRow("Keyboard", m_keyboard));      addSep();
    cl->addWidget(summaryRow("Language", m_locale));        addSep();
    cl->addWidget(summaryRow("Time zone", m_tz));

    m_warning = Ui::danger("");

    lay->addWidget(card);
    lay->addWidget(m_warning);
    lay->addStretch();
}

void SummaryPage::refresh() {
    m_disk->setText(QString("%1  (%2)").arg(m_state->diskLabel, m_state->disk));
    m_encrypt->setText(m_state->encrypt
        ? "On — the passphrase is asked for at every start"
        : "Off — the disk can be read by anyone who holds it");
    m_encrypt->setStyleSheet(QString("font-size:12px;color:%1;")
                             .arg(m_state->encrypt ? Theme::TEXT_PRI : Theme::WARNING));
    m_user->setText(m_state->username);
    m_host->setText(m_state->hostname);
    m_keyboard->setText(m_state->kbLabel);
    m_locale->setText(m_state->locale);
    m_tz->setText(m_state->timezone);
    m_warning->setText(QString("Everything on %1 (%2) will be deleted. This cannot be undone.")
                       .arg(m_state->diskLabel, m_state->disk));
}
