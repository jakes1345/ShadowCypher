#pragma once
#include <QByteArray>
#include <QList>
#include <QString>
#include <memory>
#include <optional>

// OpenPGP for end-to-end encryption, through RNP (librnp, the library
// Thunderbird uses). It reads and writes exactly what the web app's
// openpgp.js does (www/js/chat-e2ee.js, js/identity.js, js/app-drive.js and
// the Worker's mail_crypto.ts): v4 Ed25519/Curve25519 keys, messages
// encrypted with AES-256 and integrity-protected (SEIPD v1).
namespace e2ee {

// A public key that passed the same checks the web app makes (readMemberKey
// in chat-e2ee.js). `data` is the key re-exported by RNP, public parts only.
struct PublicKey {
    QString userId;
    QString handle;
    QString fingerprint;   // lowercase hex, as openpgp.js prints it
    QByteArray data;
};

// Checks a key as the server sent it: it parses, it is one public key, its
// fingerprint is the one the server stated (if any), and it has the user ID
// handle@shadowcypher.site (if a handle is given). On failure, `reason` says why
// in the web app's words.
std::optional<PublicKey> readPublicKey(const QByteArray& armored, const QString& statedFingerprint,
                                       const QString& handle, QString* reason = nullptr);

enum class Verified { Yes, No, Unknown };

struct Opened {
    QByteArray data;       // the literal data
    Verified verified = Verified::Unknown;
};

struct MailBody {
    std::optional<QString> text;
    std::optional<QString> html;
};

// The user's own private key, unlocked. Lives in memory only, for as long as
// the app keeps this object; it is never written anywhere.
class IdentityKey {
public:
    // Unlocks the armored, passphrase-locked key from the server with the kek.
    static std::unique_ptr<IdentityKey> unlock(const QByteArray& armoredLocked, const QByteArray& kek,
                                               QString* error = nullptr);
    ~IdentityKey();
    IdentityKey(const IdentityKey&) = delete;
    IdentityKey& operator=(const IdentityKey&) = delete;

    QString fingerprint() const { return m_fingerprint; }
    PublicKey publicKey() const;

    // Encrypts to every recipient (they should include this user, as the web app
    // does) and signs with this key. Binary OpenPGP message, or nothing.
    std::optional<QByteArray> encryptAndSign(const QByteArray& data, const QList<PublicKey>& recipients,
                                             QString* error = nullptr) const;
    // Encrypts to this user's own key only, unsigned (Drive files).
    std::optional<QByteArray> encryptToSelf(const QByteArray& data, QString* error = nullptr) const;

    // Decrypts an encrypted message (binary or armored). Refuses anything that
    // was not encrypted with integrity protection. With `sender`, the signature
    // must be that key's to count as verified; without, it is Unknown.
    std::optional<Opened> decrypt(const QByteArray& message, const PublicKey* sender,
                                  QString* error = nullptr) const;

    // Chat: the {"v":2,"pgp":"<base64>"} envelope of chat-e2ee.js.
    std::optional<QString> encryptChat(const QString& text, const QList<PublicKey>& recipients,
                                       QString* error = nullptr) const;
    struct ChatText { QString text; Verified verified; };
    std::optional<ChatText> decryptChat(const QString& content, const PublicKey* sender,
                                        QString* error = nullptr) const;

    // Shadow Mail: `body_pgp`, the armored {v:1,text,html} sealed by mail_crypto.ts.
    std::optional<MailBody> openMail(const QString& armored, QString* error = nullptr) const;

private:
    IdentityKey() = default;
    QByteArray m_secret;        // the secret key, its passphrase removed; wiped on destruction
    QByteArray m_public;
    QString m_fingerprint;
};

// Text as the web app gets it back from openpgp.js: CRLF becomes LF.
QString textFromLiteral(const QByteArray& data);

}  // namespace e2ee
