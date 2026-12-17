#include "Tls.h"
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QHostAddress>
#include <QSaveFile>
#include <openssl/bio.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/rand.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>
#include <memory>

namespace {

template <typename T, void (*F)(T*)>
struct Deleter { void operator()(T* p) const { if (p) F(p); } };
using PKey = std::unique_ptr<EVP_PKEY, Deleter<EVP_PKEY, EVP_PKEY_free>>;
using Cert = std::unique_ptr<X509, Deleter<X509, X509_free>>;
using Bio  = std::unique_ptr<BIO, Deleter<BIO, BIO_free_all>>;

QByteArray bioBytes(BIO* bio) {
    char* data = nullptr;
    const long n = BIO_get_mem_data(bio, &data);
    return n > 0 ? QByteArray(data, int(n)) : QByteArray();
}

QString fingerprintOf(const QSslCertificate& c) {
    return QString::fromLatin1(c.digest(QCryptographicHash::Sha256).toHex(':').toUpper());
}

}  // namespace

TlsIdentity createIdentity(const QStringList& names, QString* error) {
    auto fail = [error](const char* what) {
        if (error) *error = QString::fromLatin1(what);
        return TlsIdentity();
    };
    PKey key(EVP_PKEY_Q_keygen(nullptr, nullptr, "EC", "P-256"));
    if (!key) return fail("could not make a key");
    Cert cert(X509_new());
    if (!cert) return fail("could not make a certificate");
    X509_set_version(cert.get(), 2);
    unsigned char serial[16];
    if (RAND_bytes(serial, sizeof serial) != 1) return fail("no randomness");
    serial[0] &= 0x7f;   // a positive number
    BIGNUM* bn = BN_bin2bn(serial, sizeof serial, nullptr);
    BN_to_ASN1_INTEGER(bn, X509_get_serialNumber(cert.get()));
    BN_free(bn);
    X509_gmtime_adj(X509_getm_notBefore(cert.get()), -24 * 3600);
    X509_gmtime_adj(X509_getm_notAfter(cert.get()), 10L * 365 * 24 * 3600);
    X509_set_pubkey(cert.get(), key.get());
    // A name of our own, copied into the certificate: newer OpenSSL hands out
    // the certificate's own subject read-only.
    std::unique_ptr<X509_NAME, Deleter<X509_NAME, X509_NAME_free>> name(X509_NAME_new());
    X509_NAME* subject = name.get();
    if (!subject) return fail("could not make a certificate name");
    const QByteArray cn = names.isEmpty() ? QByteArray("shadowcypher.local") : names.first().toLatin1();
    X509_NAME_add_entry_by_txt(subject, "O", MBSTRING_ASC, reinterpret_cast<const unsigned char*>("ShadowCypher Guard"), -1, -1, 0);
    X509_NAME_add_entry_by_txt(subject, "CN", MBSTRING_ASC, reinterpret_cast<const unsigned char*>(cn.constData()), -1, -1, 0);
    X509_set_subject_name(cert.get(), subject);
    X509_set_issuer_name(cert.get(), subject);

    QStringList alt;
    for (const QString& n : names)
        alt.append((QHostAddress(n).isNull() ? QStringLiteral("DNS:") : QStringLiteral("IP:")) + n);
    X509V3_CTX ctx;
    X509V3_set_ctx_nodb(&ctx);
    X509V3_set_ctx(&ctx, cert.get(), cert.get(), nullptr, nullptr, 0);
    const QList<QPair<int, QByteArray>> exts = {
        {NID_subject_alt_name, alt.join(QLatin1Char(',')).toLatin1()},
        {NID_basic_constraints, "critical,CA:FALSE"},
        {NID_key_usage, "critical,digitalSignature"},
        {NID_ext_key_usage, "serverAuth"},
    };
    for (const auto& [nid, value] : exts) {
        if (value.isEmpty()) continue;
        X509_EXTENSION* ext = X509V3_EXT_conf_nid(nullptr, &ctx, nid, value.constData());
        if (!ext) return fail("bad certificate extension");
        X509_add_ext(cert.get(), ext, -1);
        X509_EXTENSION_free(ext);
    }
    if (X509_sign(cert.get(), key.get(), EVP_sha256()) == 0) return fail("could not sign the certificate");

    Bio keyBio(BIO_new(BIO_s_mem())), certBio(BIO_new(BIO_s_mem()));
    if (!PEM_write_bio_PrivateKey(keyBio.get(), key.get(), nullptr, nullptr, 0, nullptr, nullptr) ||
        !PEM_write_bio_X509(certBio.get(), cert.get()))
        return fail("could not write the certificate");
    TlsIdentity id;
    id.certificate = QSslCertificate(bioBytes(certBio.get()), QSsl::Pem);
    id.key = QSslKey(bioBytes(keyBio.get()), QSsl::Ec, QSsl::Pem);
    if (id.certificate.isNull() || id.key.isNull()) return fail("Qt could not read the new certificate");
    id.fingerprint = fingerprintOf(id.certificate);
    return id;
}

TlsIdentity loadOrCreateIdentity(const QString& directory, const QStringList& names, QString* error) {
    QDir().mkpath(directory);
    const QString keyPath = directory + QStringLiteral("/key.pem");
    const QString certPath = directory + QStringLiteral("/cert.pem");
    QFile keyFile(keyPath), certFile(certPath);
    if (keyFile.open(QIODevice::ReadOnly) && certFile.open(QIODevice::ReadOnly)) {
        TlsIdentity id;
        id.key = QSslKey(keyFile.readAll(), QSsl::Ec, QSsl::Pem);
        id.certificate = QSslCertificate(certFile.readAll(), QSsl::Pem);
        if (!id.key.isNull() && !id.certificate.isNull()) {
            id.fingerprint = fingerprintOf(id.certificate);
            return id;
        }
        // Unreadable: make a new pair rather than run without HTTPS.
    }
    TlsIdentity id = createIdentity(names, error);
    if (id.key.isNull()) return id;
    QSaveFile k(keyPath), c(certPath);
    if (!k.open(QIODevice::WriteOnly) || !c.open(QIODevice::WriteOnly)) {
        if (error) *error = QStringLiteral("cannot save the certificate in ") + directory;
        return TlsIdentity();
    }
    k.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    k.write(id.key.toPem());
    c.write(id.certificate.toPem());
    if (!k.commit() || !c.commit()) {
        if (error) *error = QStringLiteral("cannot save the certificate in ") + directory;
        return TlsIdentity();
    }
    QFile::setPermissions(keyPath, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    return id;
}
