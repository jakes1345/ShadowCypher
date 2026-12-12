#include "EncryptPage.h"
#include "../theme.h"
#include "../ui.h"
#include <QHBoxLayout>
#include <QMessageBox>
#include <QVBoxLayout>

static QString checkStyle() {
    return QString(
        "QCheckBox { font-size:13px; font-weight:600; color:#E6EDF3; spacing:10px; }"
        "QCheckBox::indicator { width:18px; height:18px; border-radius:5px;"
        " border:2px solid %1; background:transparent; }"
        "QCheckBox::indicator:checked { background:%2; border-color:%2; }"
        "QCheckBox::indicator:focus { border-color:%3; }"
    ).arg(Theme::TEXT_DIM, Theme::ACCENT, Theme::TEXT_PRI);
}

EncryptPage::EncryptPage(InstallState* state, QWidget* parent)
    : QWidget(parent), m_state(state)
{
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(48, 40, 48, 40);
    lay->setSpacing(16);

    Ui::addHeader(lay, "STEP 3 — ENCRYPTION", "Disk encryption",
        "With encryption on, the system partition is unreadable without your passphrase "
        "(LUKS2, AES-256). You type it each time the computer starts. The small /boot partition "
        "holds the kernel and stays unencrypted, because it has to be read before you can type anything.");

    m_enableBox = new QCheckBox("Encrypt the disk (recommended)");
    m_enableBox->setChecked(m_state->encrypt);
    m_enableBox->setStyleSheet(checkStyle());
    lay->addWidget(m_enableBox);

    m_fields = new QWidget;
    auto* fl = new QVBoxLayout(m_fields);
    fl->setContentsMargins(0, 0, 0, 0);
    fl->setSpacing(12);

    m_pass1 = new QLineEdit;
    m_pass1->setEchoMode(QLineEdit::Password);
    m_pass1->setPlaceholderText("8 characters or more; several words are better");
    m_pass1->setStyleSheet(Ui::entryStyle());
    m_pass2 = new QLineEdit;
    m_pass2->setEchoMode(QLineEdit::Password);
    m_pass2->setPlaceholderText("The same passphrase again");
    m_pass2->setStyleSheet(Ui::entryStyle());

    m_show = new QCheckBox("Show what I type");
    m_show->setStyleSheet(checkStyle() + "QCheckBox { font-size:12px; font-weight:400; }");
    connect(m_show, &QCheckBox::toggled, this, [this](bool on) {
        const auto mode = on ? QLineEdit::Normal : QLineEdit::Password;
        m_pass1->setEchoMode(mode);
        m_pass2->setEchoMode(mode);
    });

    m_layoutNote = Ui::hint("");

    fl->addWidget(Ui::field("Passphrase", m_pass1));
    fl->addWidget(Ui::field("Passphrase again", m_pass2));
    fl->addWidget(m_show);
    fl->addWidget(m_layoutNote);
    fl->addWidget(Ui::caution(
        "There is no way around a forgotten passphrase: without it, what is on the disk is gone."));
    lay->addWidget(m_fields);

    m_offNote = Ui::danger(
        "Without encryption, anyone who has the computer or the disk in their hands can read "
        "everything on it, with no password at all.");
    lay->addWidget(m_offNote);
    lay->addStretch();

    auto update = [this](bool on) {
        m_state->encrypt = on;
        m_fields->setVisible(on);
        m_offNote->setVisible(!on);
    };
    connect(m_enableBox, &QCheckBox::toggled, this, update);
    update(m_state->encrypt);
    refresh();
}

void EncryptPage::refresh() {
    m_layoutNote->setText(QString(
        "The start-up prompt will use the keyboard layout you chose: %1.").arg(m_state->kbLabel));
}

void EncryptPage::save() {
    m_state->encrypt        = m_enableBox->isChecked();
    m_state->diskPassphrase = m_state->encrypt ? m_pass1->text() : QString();
}

void EncryptPage::forget() {
    Ui::forget(m_pass1);
    Ui::forget(m_pass2);
}

bool EncryptPage::validate() {
    if (!m_enableBox->isChecked()) return true;
    if (m_pass1->text().length() < 8) {
        QMessageBox::warning(this, "Passphrase", "The passphrase needs 8 characters or more.");
        return false;
    }
    if (m_pass1->text() != m_pass2->text()) {
        QMessageBox::warning(this, "Passphrase", "The two passphrases are not the same.");
        return false;
    }
    if (m_pass1->text().contains('\n') || m_pass1->text().contains('\r')) {
        QMessageBox::warning(this, "Passphrase", "The passphrase cannot contain a line break.");
        return false;
    }
    return true;
}
