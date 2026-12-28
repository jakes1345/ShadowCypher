#include "ChatCrypto.h"
#include <QJsonDocument>
#include <QJsonObject>
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <memory>

namespace chatcrypto {
namespace {

constexpr int kKeyLen = 32, kNonceLen = 12, kTagLen = 16, kRounds = 150000;
constexpr char kSalt[] = "shadowcypher-chat-v1";

using CipherCtx = std::unique_ptr<EVP_CIPHER_CTX, decltype(&EVP_CIPHER_CTX_free)>;

const unsigned char* bytes(const QByteArray& b) { return reinterpret_cast<const unsigned char*>(b.constData()); }
unsigned char* bytes(QByteArray& b) { return reinterpret_cast<unsigned char*>(b.data()); }

}  // namespace

QByteArray deriveKey(const QString& password) {
    if (password.isEmpty()) return {};
    const QByteArray pw = password.toUtf8();
    QByteArray key(kKeyLen, Qt::Uninitialized);
    if (PKCS5_PBKDF2_HMAC(pw.constData(), static_cast<int>(pw.size()),
                          reinterpret_cast<const unsigned char*>(kSalt), sizeof(kSalt) - 1,
                          kRounds, EVP_sha256(), kKeyLen, bytes(key)) != 1)
        return {};
    return key;
}

std::optional<QString> encrypt(const QByteArray& key, const QString& plaintext, const QByteArray& fixedNonce) {
    if (key.size() != kKeyLen) return std::nullopt;
    QByteArray nonce = fixedNonce;
    if (nonce.isEmpty()) {
        nonce.resize(kNonceLen);
        if (RAND_bytes(bytes(nonce), kNonceLen) != 1) return std::nullopt;
    }
    if (nonce.size() != kNonceLen) return std::nullopt;

    const QByteArray pt = plaintext.toUtf8();
    QByteArray out(pt.size() + kTagLen, Qt::Uninitialized);
    CipherCtx ctx(EVP_CIPHER_CTX_new(), &EVP_CIPHER_CTX_free);
    int len = 0, total = 0;
    if (!ctx
        || EVP_EncryptInit_ex(ctx.get(), EVP_aes_256_gcm(), nullptr, nullptr, nullptr) != 1
        || EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_GCM_SET_IVLEN, kNonceLen, nullptr) != 1
        || EVP_EncryptInit_ex(ctx.get(), nullptr, nullptr, bytes(key), bytes(nonce)) != 1
        || EVP_EncryptUpdate(ctx.get(), bytes(out), &len, bytes(pt), static_cast<int>(pt.size())) != 1)
        return std::nullopt;
    total = len;
    if (EVP_EncryptFinal_ex(ctx.get(), bytes(out) + total, &len) != 1) return std::nullopt;
    total += len;
    // WebCrypto puts the tag after the ciphertext; so do we.
    if (EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_GCM_GET_TAG, kTagLen, bytes(out) + total) != 1)
        return std::nullopt;
    out.resize(total + kTagLen);

    const QJsonObject env{{"v", 1},
                          {"ct", QString::fromLatin1(out.toBase64())},
                          {"nonce", QString::fromLatin1(nonce.toBase64())}};
    return QString::fromUtf8(QJsonDocument(env).toJson(QJsonDocument::Compact));
}

bool isEncrypted(const QString& content) {
    const QJsonDocument doc = QJsonDocument::fromJson(content.toUtf8());
    if (!doc.isObject()) return false;
    const QJsonObject o = doc.object();
    return o.value("v").toInt() == 1 && !o.value("ct").toString().isEmpty();
}

bool isIdentityEncrypted(const QString& content) {
    const QJsonDocument doc = QJsonDocument::fromJson(content.toUtf8());
    if (!doc.isObject()) return false;
    const QJsonObject o = doc.object();
    return o.value("v").toInt() == 2 && !o.value("pgp").toString().isEmpty();
}

std::optional<QString> decrypt(const QByteArray& key, const QString& content) {
    if (key.size() != kKeyLen || !isEncrypted(content)) return std::nullopt;
    const QJsonObject o = QJsonDocument::fromJson(content.toUtf8()).object();
    const QByteArray ct = QByteArray::fromBase64(o.value("ct").toString().toLatin1());
    const QByteArray nonce = QByteArray::fromBase64(o.value("nonce").toString().toLatin1());
    if (ct.size() < kTagLen || nonce.size() != kNonceLen) return std::nullopt;

    const int ctLen = static_cast<int>(ct.size()) - kTagLen;
    QByteArray tag = ct.right(kTagLen);
    QByteArray pt(ctLen, Qt::Uninitialized);
    CipherCtx ctx(EVP_CIPHER_CTX_new(), &EVP_CIPHER_CTX_free);
    int len = 0, total = 0;
    if (!ctx
        || EVP_DecryptInit_ex(ctx.get(), EVP_aes_256_gcm(), nullptr, nullptr, nullptr) != 1
        || EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_GCM_SET_IVLEN, kNonceLen, nullptr) != 1
        || EVP_DecryptInit_ex(ctx.get(), nullptr, nullptr, bytes(key), bytes(nonce)) != 1
        || EVP_DecryptUpdate(ctx.get(), bytes(pt), &len, bytes(ct), ctLen) != 1)
        return std::nullopt;
    total = len;
    if (EVP_CIPHER_CTX_ctrl(ctx.get(), EVP_CTRL_GCM_SET_TAG, kTagLen, bytes(tag)) != 1
        || EVP_DecryptFinal_ex(ctx.get(), bytes(pt) + total, &len) != 1)
        return std::nullopt;   // wrong password or tampered
    total += len;
    pt.resize(total);
    return QString::fromUtf8(pt);
}

}  // namespace chatcrypto
