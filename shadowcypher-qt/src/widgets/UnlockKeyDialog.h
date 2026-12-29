#pragma once
#include <QDialog>

class QLabel;
class QLineEdit;
class QPushButton;

// Asks for the account password once per session to unlock the user's
// identity key (see crypto/IdentitySession.h). The password stays on this
// computer: only a value derived from it is sent, to prove it to the server.
class UnlockKeyDialog : public QDialog {
    Q_OBJECT
public:
    explicit UnlockKeyDialog(const QString& why, QWidget* parent = nullptr);

    // Shows the dialog unless the key is already unlocked. True once it is.
    static bool ensureUnlocked(QWidget* parent, const QString& why);

private:
    void tryUnlock();

    QLineEdit*   m_password;
    QPushButton* m_unlockBtn;
    QLabel*      m_status;
};
