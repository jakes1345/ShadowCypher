#pragma once
#include <QByteArray>
#include <QJsonObject>
#include <QString>
#include <optional>

// The split password, exactly as the web app does it (www/js/identity.js):
//
//   master      = Argon2id(password, salt, m, t, p), 32 bytes
//   loginSecret = base64url(HKDF-SHA256(master, info "shadowcypher/auth/v1"))
//   kek         = base64url(HKDF-SHA256(master, info "shadowcypher/key-encryption/v1"))
//
// The kek is the passphrase on the user's OpenPGP private key and never leaves
// this computer. The login secret proves the password to the server
// (POST /v1/identity/me/locked); the password itself is never sent anywhere.
namespace identitykdf {

struct Secrets {
    QByteArray loginSecret;   // 43 base64url characters
    QByteArray kek;           // 43 base64url characters
    ~Secrets();               // wipes both
};

// The salt for parameters the server sent, or nothing (with a reason) when they
// are not v1 Argon2id or are outside the web app's limits: a downgrade or a DoS.
std::optional<QByteArray> validateKdf(const QJsonObject& kdf, QString* error = nullptr);

// Raw Argon2id (version 0x13), as hash-wasm computes it. Empty on failure.
QByteArray argon2id(const QByteArray& password, const QByteArray& salt,
                    quint32 memoryKiB, quint32 iterations, quint32 parallelism, int length = 32);

// HKDF-SHA256 with an empty salt, as WebCrypto does it for the web app.
QByteArray hkdfSha256(const QByteArray& master, const QByteArray& info, int length = 32);

QByteArray base64Url(const QByteArray& bytes);

// Both secrets from the password. Slow on purpose (Argon2id): run it off the UI thread.
std::optional<Secrets> deriveSecrets(const QString& password, const QJsonObject& kdf, QString* error = nullptr);

}  // namespace identitykdf
