#pragma once
#include <QLabel>
#include <QLineEdit>
#include <QNetworkAccessManager>
#include <QPushButton>
#include <QWidget>

// "Is this password in a leak?" Asks Have I Been Pwned's Pwned Passwords range API the
// private way (shadow::PwnedPasswords): only the first five characters of the password's
// SHA-1 are sent, and the field is cleared once the answer is in. Nothing is stored.
class PasswordCheckPanel : public QWidget {
    Q_OBJECT
public:
    explicit PasswordCheckPanel(QWidget* parent = nullptr);

private slots:
    void check();

private:
    QLineEdit* m_field;
    QPushButton* m_button;
    QLabel* m_result;
    QNetworkAccessManager m_net;
};
