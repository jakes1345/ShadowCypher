#pragma once
#include <QByteArray>
#include <QString>
#include <optional>

// Chat encryption, the same as the web app's (www/js/app.js, chatEncrypt):
//   key   = PBKDF2-SHA256(room password, "shadowcypher-chat-v1", 150000 rounds), 32 bytes
//   cipher = AES-256-GCM, a random 12-byte nonce per message
//   content sent = {"v":1,"ct":base64(ciphertext || 16-byte tag),"nonce":base64(nonce)}
// Everyone who enters the same password can read the room, on the web or here;
// the server only ever sees the envelope.
namespace chatcrypto {

// 32 bytes, or empty if the password is empty or derivation failed.
QByteArray deriveKey(const QString& password);

// The JSON envelope, or nothing if encryption failed (never the plaintext).
// nonce: for tests only; empty means a fresh random one.
std::optional<QString> encrypt(const QByteArray& key, const QString& plaintext,
                               const QByteArray& nonce = {});

// True when content is an envelope the web app would treat as encrypted.
bool isEncrypted(const QString& content);

// True for {"v":2,"pgp":...}: a DM or team-room message the web app encrypted
// to each member's OpenPGP identity key. Only the web app holds the private
// key that opens it, so the desktop app shows that it is there but can't read it.
bool isIdentityEncrypted(const QString& content);

// The plaintext, or nothing for a wrong key or a damaged message.
std::optional<QString> decrypt(const QByteArray& key, const QString& content);

}  // namespace chatcrypto
