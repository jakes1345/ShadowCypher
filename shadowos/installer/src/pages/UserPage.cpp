#include "UserPage.h"
#include "../theme.h"
#include "../ui.h"
#include <QHBoxLayout>
#include <QMessageBox>
#include <QRegularExpression>
#include <QVBoxLayout>

UserPage::UserPage(InstallState* state, QWidget* parent)
    : QWidget(parent), m_state(state)
{
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(48, 40, 48, 40);
    lay->setSpacing(16);

    Ui::addHeader(lay, "STEP 4 — YOUR ACCOUNT", "Create your account",
        "This is the account you log in with. It can do administrative work with sudo and this "
        "password; the root account itself stays locked.");

    m_username = new QLineEdit;
    m_username->setText(m_state->username);
    m_username->setPlaceholderText("lowercase letters and digits, for example shadow");
    m_username->setStyleSheet(Ui::entryStyle());

    m_password = new QLineEdit;
    m_password->setEchoMode(QLineEdit::Password);
    m_password->setPlaceholderText("8 characters or more");
    m_password->setStyleSheet(Ui::entryStyle());

    m_password2 = new QLineEdit;
    m_password2->setEchoMode(QLineEdit::Password);
    m_password2->setPlaceholderText("The same password again");
    m_password2->setStyleSheet(Ui::entryStyle());

    m_hostname = new QLineEdit;
    m_hostname->setText(m_state->hostname);
    m_hostname->setStyleSheet(Ui::entryStyle());

    lay->addWidget(Ui::field("Account name", m_username));
    auto* pwRow = new QHBoxLayout;
    pwRow->setSpacing(12);
    pwRow->addWidget(Ui::field("Password", m_password), 1);
    pwRow->addWidget(Ui::field("Password again", m_password2), 1);
    lay->addLayout(pwRow);
    lay->addWidget(Ui::field("Computer name", m_hostname));
    lay->addWidget(Ui::hint(
        "The suggested names are the same on every ShadowOS installation. Keeping them means "
        "neither name says anything about you to a network or in a file you share."));
    lay->addStretch();
}

bool UserPage::validate() {
    static const QRegularExpression validUser("^[a-z_][a-z0-9_-]{0,30}$");
    static const QRegularExpression validHost("^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$");

    if (!validUser.match(m_username->text()).hasMatch()) {
        QMessageBox::warning(this, "Account name",
            "The account name starts with a lowercase letter and uses only a-z, 0-9, - and _.");
        return false;
    }
    if (m_password->text().length() < 8) {
        QMessageBox::warning(this, "Password", "The password needs 8 characters or more.");
        return false;
    }
    if (m_password->text() != m_password2->text()) {
        QMessageBox::warning(this, "Password", "The two passwords are not the same.");
        return false;
    }
    if (m_password->text().contains('\n') || m_password->text().contains('\r')) {
        QMessageBox::warning(this, "Password", "The password cannot contain a line break.");
        return false;
    }
    if (!validHost.match(m_hostname->text()).hasMatch()) {
        QMessageBox::warning(this, "Computer name",
            "The computer name uses letters, digits and -, and does not start or end with -.");
        return false;
    }
    return true;
}

void UserPage::save() {
    m_state->username = m_username->text();
    m_state->password = m_password->text();
    m_state->hostname = m_hostname->text();
}

void UserPage::forget() {
    Ui::forget(m_password);
    Ui::forget(m_password2);
}
