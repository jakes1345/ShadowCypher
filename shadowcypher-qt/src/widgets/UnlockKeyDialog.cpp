#include "UnlockKeyDialog.h"
#include "../crypto/IdentitySession.h"
#include <QHBoxLayout>
#include <QLabel>
#include <QLineEdit>
#include <QPushButton>
#include <QVBoxLayout>

UnlockKeyDialog::UnlockKeyDialog(const QString& why, QWidget* parent) : QDialog(parent) {
    setWindowTitle("Unlock your encryption key");
    setModal(true);
    setMinimumWidth(440);
    setStyleSheet(R"(
        QDialog { background: #080c1a; }
        QLabel { color: #94a3b8; font-size: 12px; }
        QLineEdit { background: #111827; color: #e2e8f0; border: 1px solid rgba(180,74,255,0.25);
                    border-radius: 6px; font-size: 13px; padding: 8px 10px; }
        QLineEdit:focus { border-color: rgba(180,74,255,0.55); }
        QPushButton { background: rgba(180,74,255,0.15); border: 1px solid rgba(180,74,255,0.5); color: #b44aff;
                      font-family: 'JetBrains Mono'; font-size: 11px; letter-spacing: 1px; padding: 8px 18px;
                      border-radius: 6px; font-weight: 700; }
        QPushButton:hover { background: rgba(180,74,255,0.25); }
        QPushButton:disabled { color: #334155; border-color: #1e293b; }
    )");

    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(22, 20, 22, 18);
    lay->setSpacing(10);

    auto* title = new QLabel("UNLOCK YOUR ENCRYPTION KEY");
    title->setStyleSheet("color: #b44aff; font-family: 'JetBrains Mono'; font-size: 12px; "
                         "letter-spacing: 2px; font-weight: 900;");
    lay->addWidget(title);

    auto* text = new QLabel(why + "\n\nEnter your ShadowCypher account password. It stays on this computer: "
                            "only a value derived from it is sent, to prove it is you, and the key is unlocked "
                            "here and kept in memory until you quit or sign out.");
    text->setWordWrap(true);
    lay->addWidget(text);

    m_password = new QLineEdit;
    m_password->setEchoMode(QLineEdit::Password);
    m_password->setPlaceholderText("Account password");
    lay->addWidget(m_password);

    m_status = new QLabel;
    m_status->setWordWrap(true);
    m_status->setStyleSheet("color: #f43f5e; font-size: 11px;");
    m_status->hide();
    lay->addWidget(m_status);

    auto* buttons = new QHBoxLayout;
    buttons->addStretch();
    auto* cancel = new QPushButton("CANCEL");
    cancel->setStyleSheet("QPushButton { background: transparent; border: 1px solid rgba(255,255,255,0.1); color: #64748b; }");
    connect(cancel, &QPushButton::clicked, this, &QDialog::reject);
    buttons->addWidget(cancel);
    m_unlockBtn = new QPushButton("UNLOCK");
    m_unlockBtn->setDefault(true);
    connect(m_unlockBtn, &QPushButton::clicked, this, &UnlockKeyDialog::tryUnlock);
    connect(m_password, &QLineEdit::returnPressed, this, &UnlockKeyDialog::tryUnlock);
    buttons->addWidget(m_unlockBtn);
    lay->addLayout(buttons);
}

void UnlockKeyDialog::tryUnlock() {
    const QString pw = m_password->text();
    if (pw.isEmpty()) return;
    m_unlockBtn->setEnabled(false);
    m_password->setEnabled(false);
    m_status->setStyleSheet("color: #94a3b8; font-size: 11px;");
    m_status->setText("Unlocking… (deriving your key takes a moment)");
    m_status->show();
    IdentitySession::instance()->unlock(pw, this, [this](bool ok, QString error) {
        m_unlockBtn->setEnabled(true);
        m_password->setEnabled(true);
        if (ok) { m_password->clear(); accept(); return; }
        m_status->setStyleSheet("color: #f43f5e; font-size: 11px;");
        m_status->setText(error);
        m_password->selectAll();
        m_password->setFocus();
    });
    m_password->clear();
}

bool UnlockKeyDialog::ensureUnlocked(QWidget* parent, const QString& why) {
    if (IdentitySession::instance()->isUnlocked()) return true;
    UnlockKeyDialog dlg(why, parent);
    dlg.exec();
    return IdentitySession::instance()->isUnlocked();
}
