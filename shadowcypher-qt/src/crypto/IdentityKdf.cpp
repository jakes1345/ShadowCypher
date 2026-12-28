#include "IdentityKdf.h"
#include <argon2.h>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/kdf.h>
#include <memory>

namespace identitykdf {
namespace {

// The web app's limits (LIMITS in www/js/identity.js, sanitizeKdf in identity.ts).
constexpr int kMMin = 19456, kMMax = 262144, kTMin = 1, kTMax = 10, kPMin = 1, kPMax = 4;

void wipe(QByteArray& b) {
    if (!b.isEmpty()) OPENSSL_cleanse(b.data(), static_cast<size_t>(b.size()));
    b.clear();
}

bool intIn(const QJsonValue& v, int lo, int hi, int* out) {
    if (!v.isDouble()) return false;
    const double d = v.toDouble();
    if (d != static_cast<double>(static_cast<qint64>(d)) || d < lo || d > hi) return false;
    *out = static_cast<int>(d);
    return true;
}

}  // namespace

Secrets::~Secrets() {
    wipe(loginSecret);
    wipe(kek);
}

std::optional<QByteArray> validateKdf(const QJsonObject& kdf, QString* error) {
    auto fail = [error](const char* why) -> std::optional<QByteArray> {
        if (error) *error = QString::fromLatin1(why);
        return std::nullopt;
    };
    if (kdf.value("v").toInt(-1) != 1 || !kdf.value("v").isDouble() || kdf.value("alg").toString() != "argon2id")
        return fail("Unsupported key-derivation parameters");
    int m = 0, t = 0, p = 0;
    if (!intIn(kdf.value("m"), kMMin, kMMax, &m) || !intIn(kdf.value("t"), kTMin, kTMax, &t)
        || !intIn(kdf.value("p"), kPMin, kPMax, &p))
        return fail("Key-derivation parameters out of range");
    const QString saltB64 = kdf.value("salt").toString();
    auto decoded = QByteArray::fromBase64Encoding(saltB64.toLatin1(), QByteArray::AbortOnBase64DecodingErrors);
    if (!decoded || decoded.decoded.size() < 16 || decoded.decoded.size() > 64) return fail("Invalid key-derivation salt");
    return decoded.decoded;
}

QByteArray argon2id(const QByteArray& password, const QByteArray& salt,
                    quint32 memoryKiB, quint32 iterations, quint32 parallelism, int length) {
    QByteArray out(length, Qt::Uninitialized);
    const int rc = argon2id_hash_raw(iterations, memoryKiB, parallelism,
                                     password.constData(), static_cast<size_t>(password.size()),
                                     salt.constData(), static_cast<size_t>(salt.size()),
                                     out.data(), static_cast<size_t>(length));
    if (rc != ARGON2_OK) return {};
    return out;
}

QByteArray hkdfSha256(const QByteArray& master, const QByteArray& info, int length) {
    std::unique_ptr<EVP_PKEY_CTX, decltype(&EVP_PKEY_CTX_free)> ctx(
        EVP_PKEY_CTX_new_id(EVP_PKEY_HKDF, nullptr), &EVP_PKEY_CTX_free);
    QByteArray out(length, Qt::Uninitialized);
    size_t outLen = static_cast<size_t>(length);
    // No salt: RFC 5869 then uses HashLen zero bytes, which is what WebCrypto
    // does with an empty salt too.
    if (!ctx || EVP_PKEY_derive_init(ctx.get()) <= 0
        || EVP_PKEY_CTX_set_hkdf_md(ctx.get(), EVP_sha256()) <= 0
        || EVP_PKEY_CTX_set1_hkdf_key(ctx.get(), reinterpret_cast<const unsigned char*>(master.constData()),
                                      static_cast<int>(master.size())) <= 0
        || EVP_PKEY_CTX_add1_hkdf_info(ctx.get(), reinterpret_cast<const unsigned char*>(info.constData()),
                                       static_cast<int>(info.size())) <= 0
        || EVP_PKEY_derive(ctx.get(), reinterpret_cast<unsigned char*>(out.data()), &outLen) <= 0
        || outLen != static_cast<size_t>(length))
        return {};
    return out;
}

QByteArray base64Url(const QByteArray& bytes) {
    return bytes.toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals);
}

std::optional<Secrets> deriveSecrets(const QString& password, const QJsonObject& kdf, QString* error) {
    const auto salt = validateKdf(kdf, error);
    if (!salt) return std::nullopt;
    QByteArray pw = password.toUtf8();
    QByteArray master = argon2id(pw, *salt, static_cast<quint32>(kdf.value("m").toInt()),
                                 static_cast<quint32>(kdf.value("t").toInt()),
                                 static_cast<quint32>(kdf.value("p").toInt()));
    wipe(pw);
    if (master.isEmpty()) {
        if (error) *error = QStringLiteral("Argon2id failed (not enough memory?)");
        return std::nullopt;
    }
    QByteArray login = hkdfSha256(master, QByteArrayLiteral("shadowcypher/auth/v1"));
    QByteArray kek = hkdfSha256(master, QByteArrayLiteral("shadowcypher/key-encryption/v1"));
    wipe(master);
    if (login.isEmpty() || kek.isEmpty()) {
        if (error) *error = QStringLiteral("HKDF failed");
        return std::nullopt;
    }
    std::optional<Secrets> s(std::in_place);
    s->loginSecret = base64Url(login);
    s->kek = base64Url(kek);
    wipe(login);
    wipe(kek);
    return s;
}

}  // namespace identitykdf
