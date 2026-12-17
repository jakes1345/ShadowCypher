#include "PasswordCheckPanel.h"
#include "PwnedPasswords.h"
#include <QHBoxLayout>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QVBoxLayout>

PasswordCheckPanel::PasswordCheckPanel(QWidget* parent) : QWidget(parent) {
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(0, 10, 0, 0);
    lay->setSpacing(6);
    auto* title = new QLabel("PASSWORD LEAK CHECK");
    title->setStyleSheet("color:#64748b; font-family:'JetBrains Mono'; font-size:10px; letter-spacing:2px;");
    lay->addWidget(title);
    auto* note = new QLabel("Checks a password against Have I Been Pwned's lists of leaked passwords. Only the first "
                            "5 characters of its SHA-1 hash leave this computer; the password itself never does.");
    note->setWordWrap(true);
    note->setStyleSheet("color:#94a3b8; font-size:11px;");
    lay->addWidget(note);
    auto* row = new QHBoxLayout;
    m_field = new QLineEdit;
    m_field->setEchoMode(QLineEdit::Password);
    m_field->setPlaceholderText("Password to check");
    m_field->setStyleSheet("QLineEdit { background:#060810; border:1px solid rgba(255,255,255,0.08); border-radius:4px; "
                           "color:#e2e8f0; padding:6px 10px; } QLineEdit:focus { border-color:#00d4ff; }");
    row->addWidget(m_field, 1);
    m_button = new QPushButton("CHECK");
    m_button->setStyleSheet("QPushButton { background:rgba(0,0,0,0.3); border:1px solid #00d4ff; color:#00d4ff; "
                            "font-family:'JetBrains Mono'; font-size:11px; padding:6px 12px; border-radius:4px; } "
                            "QPushButton:disabled { color:#334155; border-color:#1e293b; }");
    row->addWidget(m_button);
    lay->addLayout(row);
    m_result = new QLabel;
    m_result->setWordWrap(true);
    m_result->setStyleSheet("color:#cbd5e1; font-size:11px;");
    lay->addWidget(m_result);
    connect(m_button, &QPushButton::clicked, this, &PasswordCheckPanel::check);
    connect(m_field, &QLineEdit::returnPressed, this, &PasswordCheckPanel::check);
}

void PasswordCheckPanel::check() {
    if (m_field->text().isEmpty()) return;
    const auto parts = shadow::PwnedPasswords::split(m_field->text());
    m_field->clear();
    m_button->setEnabled(false);
    m_result->setText("Checking…");
    QNetworkRequest req(shadow::PwnedPasswords::rangeUrl(parts.prefix));
    // Padding hides the real size of the answer, and with it a hint about the prefix.
    req.setRawHeader("Add-Padding", "true");
    req.setRawHeader("User-Agent", "ShadowCypher-desktop");
    req.setTransferTimeout(15000);
    QNetworkReply* reply = m_net.get(req);
    const QString suffix = parts.suffix;
    connect(reply, &QNetworkReply::finished, this, [this, reply, suffix] {
        reply->deleteLater();
        m_button->setEnabled(true);
        if (reply->error() != QNetworkReply::NoError) {
            m_result->setStyleSheet("color:#ffb84d; font-size:11px;");
            m_result->setText("Could not reach Have I Been Pwned: " + reply->errorString());
            return;
        }
        const qint64 n = shadow::PwnedPasswords::count(suffix, reply->readAll());
        m_result->setStyleSheet(n > 0 ? "color:#f43f5e; font-size:11px;" : "color:#10b981; font-size:11px;");
        m_result->setText(shadow::PwnedPasswords::verdict(n));
    });
}
