#include "Pgp.h"
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <openssl/crypto.h>
#include <rnp/rnp.h>
#include <rnp/rnp_err.h>

namespace e2ee {
namespace {

constexpr char kDomain[] = "shadowcypher.site";

// ── Small RAII holders for RNP handles ──────────────────────────────────────

struct Ffi {
    rnp_ffi_t h = nullptr;
    Ffi() { if (rnp_ffi_create(&h, "GPG", "GPG") != RNP_SUCCESS) h = nullptr; }
    ~Ffi() { if (h) rnp_ffi_destroy(h); }
    Ffi(const Ffi&) = delete;
    Ffi& operator=(const Ffi&) = delete;
};

struct Input {
    rnp_input_t h = nullptr;
    explicit Input(const QByteArray& data) {
        if (rnp_input_from_memory(&h, reinterpret_cast<const uint8_t*>(data.constData()),
                                  static_cast<size_t>(data.size()), true) != RNP_SUCCESS)
            h = nullptr;
    }
    ~Input() { if (h) rnp_input_destroy(h); }
    Input(const Input&) = delete;
    Input& operator=(const Input&) = delete;
};

struct Output {
    rnp_output_t h = nullptr;
    Output() { if (rnp_output_to_memory(&h, 0) != RNP_SUCCESS) h = nullptr; }
    ~Output() { if (h) rnp_output_destroy(h); }
    Output(const Output&) = delete;
    Output& operator=(const Output&) = delete;
    // A copy of what was written; `wipeAfter` clears RNP's own buffer too.
    QByteArray bytes(bool wipeAfter = false) const {
        uint8_t* buf = nullptr;
        size_t len = 0;
        if (!h || rnp_output_memory_get_buf(h, &buf, &len, false) != RNP_SUCCESS) return {};
        QByteArray out(reinterpret_cast<const char*>(buf), static_cast<qsizetype>(len));
        if (wipeAfter && buf && len) OPENSSL_cleanse(buf, len);
        return out;
    }
};

struct Key {
    rnp_key_handle_t h = nullptr;
    Key() = default;
    explicit Key(rnp_key_handle_t k) : h(k) {}
    ~Key() { if (h) rnp_key_handle_destroy(h); }
    Key(Key&& o) noexcept : h(o.h) { o.h = nullptr; }
    Key(const Key&) = delete;
    Key& operator=(const Key&) = delete;
};

struct Buffer {
    char* p = nullptr;
    ~Buffer() { if (p) rnp_buffer_destroy(p); }
    QString str() const { return p ? QString::fromUtf8(p) : QString(); }
};

void set(QString* out, const QString& s) { if (out) *out = s; }

QString fingerprintOf(rnp_key_handle_t key) {
    Buffer b;
    if (rnp_key_get_fprint(key, &b.p) != RNP_SUCCESS) return {};
    return b.str().toLower();
}

QString primaryFingerprintOf(rnp_key_handle_t key) {
    bool primary = false;
    if (rnp_key_is_primary(key, &primary) != RNP_SUCCESS) return {};
    if (primary) return fingerprintOf(key);
    Buffer b;
    if (rnp_key_get_primary_fprint(key, &b.p) != RNP_SUCCESS) return {};
    return b.str().toLower();
}

bool importKeys(rnp_ffi_t ffi, const QByteArray& data, uint32_t flags) {
    Input in(data);
    return in.h && rnp_import_keys(ffi, in.h, flags, nullptr) == RNP_SUCCESS;
}

// Every primary key in the ring.
std::vector<Key> primaryKeys(rnp_ffi_t ffi) {
    std::vector<Key> out;
    rnp_identifier_iterator_t it = nullptr;
    if (rnp_identifier_iterator_create(ffi, &it, "fingerprint") != RNP_SUCCESS) return out;
    const char* id = nullptr;
    while (rnp_identifier_iterator_next(it, &id) == RNP_SUCCESS && id) {
        rnp_key_handle_t k = nullptr;
        if (rnp_locate_key(ffi, "fingerprint", id, &k) != RNP_SUCCESS || !k) continue;
        Key key(k);
        bool primary = false;
        if (rnp_key_is_primary(k, &primary) == RNP_SUCCESS && primary) out.push_back(std::move(key));
    }
    rnp_identifier_iterator_destroy(it);
    return out;
}

Key locate(rnp_ffi_t ffi, const QString& fingerprint) {
    rnp_key_handle_t k = nullptr;
    const QByteArray fp = fingerprint.toUpper().toLatin1();
    if (rnp_locate_key(ffi, "fingerprint", fp.constData(), &k) != RNP_SUCCESS) return Key();
    return Key(k);
}

QByteArray exportKey(rnp_key_handle_t key, uint32_t flags, bool wipe) {
    Output out;
    if (!out.h || rnp_key_export(key, out.h, flags | RNP_KEY_EXPORT_SUBKEYS) != RNP_SUCCESS) return {};
    return out.bytes(wipe);
}

void wipe(QByteArray& b) {
    if (!b.isEmpty()) OPENSSL_cleanse(b.data(), static_cast<size_t>(b.size()));
    b.clear();
}

}  // namespace

QString textFromLiteral(const QByteArray& data) {
    QString s = QString::fromUtf8(data);
    s.replace(QStringLiteral("\r\n"), QStringLiteral("\n"));
    return s;
}

// ── Public keys ─────────────────────────────────────────────────────────────

std::optional<PublicKey> readPublicKey(const QByteArray& armored, const QString& statedFingerprint,
                                       const QString& handle, QString* reason) {
    Ffi ffi;
    if (!ffi.h) { set(reason, "OpenPGP is not available"); return std::nullopt; }
    if (armored.isEmpty() || !importKeys(ffi.h, armored, RNP_LOAD_SAVE_PUBLIC_KEYS | RNP_LOAD_SAVE_SECRET_KEYS)) {
        set(reason, "the key could not be read");
        return std::nullopt;
    }
    std::vector<Key> primaries = primaryKeys(ffi.h);
    if (primaries.size() != 1) { set(reason, "not a single key"); return std::nullopt; }
    rnp_key_handle_t key = primaries.front().h;

    bool secret = false;
    rnp_key_have_secret(key, &secret);
    if (secret) { set(reason, "not a public key"); return std::nullopt; }

    const QString fp = fingerprintOf(key);
    if (fp.isEmpty()) { set(reason, "the key could not be read"); return std::nullopt; }
    if (!statedFingerprint.isEmpty() && fp != statedFingerprint.toLower()) {
        set(reason, "fingerprint does not match the key");
        return std::nullopt;
    }

    if (!handle.isEmpty()) {
        const QString want = (handle + "@" + kDomain).toLower();
        static const QRegularExpression emailRe(QStringLiteral("<([^>]+)>"));
        size_t count = 0;
        rnp_key_get_uid_count(key, &count);
        bool found = false;
        for (size_t i = 0; i < count && !found; ++i) {
            Buffer uid;
            if (rnp_key_get_uid_at(key, i, &uid.p) != RNP_SUCCESS) continue;
            const auto m = emailRe.match(uid.str());
            found = m.hasMatch() && m.captured(1).toLower() == want;
        }
        if (!found) { set(reason, "key is not for @" + handle); return std::nullopt; }
    }

    PublicKey out;
    out.handle = handle;
    out.fingerprint = fp;
    out.data = exportKey(key, RNP_KEY_EXPORT_PUBLIC, false);
    if (out.data.isEmpty()) { set(reason, "the key could not be read"); return std::nullopt; }
    return out;
}

// ── The user's own key ─────────────────────────────────────────────────────

std::unique_ptr<IdentityKey> IdentityKey::unlock(const QByteArray& armoredLocked, const QByteArray& kek, QString* error) {
    Ffi ffi;
    if (!ffi.h) { set(error, "OpenPGP is not available"); return nullptr; }
    if (!importKeys(ffi.h, armoredLocked, RNP_LOAD_SAVE_PUBLIC_KEYS | RNP_LOAD_SAVE_SECRET_KEYS)) {
        set(error, "your encryption key could not be read");
        return nullptr;
    }
    std::vector<Key> primaries = primaryKeys(ffi.h);
    if (primaries.size() != 1) { set(error, "your encryption key could not be read"); return nullptr; }
    rnp_key_handle_t primary = primaries.front().h;
    bool secret = false;
    if (rnp_key_have_secret(primary, &secret) != RNP_SUCCESS || !secret) {
        set(error, "the server sent a key without its private part");
        return nullptr;
    }

    // Take the passphrase off the primary key and each subkey, in memory only.
    const QByteArray pass = kek;   // NUL-terminated by QByteArray
    auto unprotect = [&](rnp_key_handle_t k) {
        bool have = false, prot = false;
        if (rnp_key_have_secret(k, &have) != RNP_SUCCESS || !have) return true;
        if (rnp_key_is_protected(k, &prot) != RNP_SUCCESS) return false;
        return !prot || rnp_key_unprotect(k, pass.constData()) == RNP_SUCCESS;
    };
    if (!unprotect(primary)) {
        set(error, "your encryption key could not be unlocked with this password");
        return nullptr;
    }
    size_t subs = 0;
    rnp_key_get_subkey_count(primary, &subs);
    for (size_t i = 0; i < subs; ++i) {
        rnp_key_handle_t s = nullptr;
        if (rnp_key_get_subkey_at(primary, i, &s) != RNP_SUCCESS || !s) continue;
        Key sub(s);
        if (!unprotect(s)) {
            set(error, "your encryption key could not be unlocked with this password");
            return nullptr;
        }
    }

    std::unique_ptr<IdentityKey> id(new IdentityKey);
    id->m_fingerprint = fingerprintOf(primary);
    id->m_secret = exportKey(primary, RNP_KEY_EXPORT_SECRET, true);
    id->m_public = exportKey(primary, RNP_KEY_EXPORT_PUBLIC, false);
    if (id->m_secret.isEmpty() || id->m_public.isEmpty() || id->m_fingerprint.isEmpty()) {
        set(error, "your encryption key could not be unlocked");
        return nullptr;
    }
    return id;
}

IdentityKey::~IdentityKey() { wipe(m_secret); }

PublicKey IdentityKey::publicKey() const {
    PublicKey k;
    k.fingerprint = m_fingerprint;
    k.data = m_public;
    return k;
}

namespace {

// A key ring for one operation: the user's unlocked key plus exactly the
// public keys the operation needs. Nothing else can sign or receive.
std::unique_ptr<Ffi> opRing(const QByteArray& secret, const QString& myFingerprint,
                            const QList<const PublicKey*>& others, QString* error) {
    auto ffi = std::make_unique<Ffi>();
    if (!ffi->h || !importKeys(ffi->h, secret, RNP_LOAD_SAVE_PUBLIC_KEYS | RNP_LOAD_SAVE_SECRET_KEYS)) {
        set(error, "OpenPGP is not available");
        return nullptr;
    }
    for (const PublicKey* k : others) {
        if (!k || k->fingerprint == myFingerprint) continue;   // already there, with its secret
        if (!importKeys(ffi->h, k->data, RNP_LOAD_SAVE_PUBLIC_KEYS)) {
            set(error, "the key for @" + k->handle + " could not be read");
            return nullptr;
        }
    }
    return ffi;
}

}  // namespace

std::optional<QByteArray> IdentityKey::encryptAndSign(const QByteArray& data, const QList<PublicKey>& recipients,
                                                      QString* error) const {
    if (recipients.isEmpty()) { set(error, "no recipients"); return std::nullopt; }
    QList<const PublicKey*> ptrs;
    for (const auto& r : recipients) ptrs << &r;
    auto ffi = opRing(m_secret, m_fingerprint, ptrs, error);
    if (!ffi) return std::nullopt;

    Input in(data);
    Output out;
    rnp_op_encrypt_t op = nullptr;
    if (!in.h || !out.h || rnp_op_encrypt_create(&op, ffi->h, in.h, out.h) != RNP_SUCCESS) {
        set(error, "encryption failed");
        return std::nullopt;
    }
    std::unique_ptr<rnp_op_encrypt_st, decltype(&rnp_op_encrypt_destroy)> guard(op, &rnp_op_encrypt_destroy);
    for (const auto& r : recipients) {
        Key k = locate(ffi->h, r.fingerprint);
        if (!k.h || rnp_op_encrypt_add_recipient(op, k.h) != RNP_SUCCESS) {
            set(error, "cannot encrypt to @" + r.handle + "'s key");
            return std::nullopt;
        }
    }
    Key me = locate(ffi->h, m_fingerprint);
    // SEIPD v1 (no AEAD), as openpgp.js 6 writes it for these keys and reads it.
    if (!me.h || rnp_op_encrypt_add_signature(op, me.h, nullptr) != RNP_SUCCESS
        || rnp_op_encrypt_set_cipher(op, RNP_ALGNAME_AES_256) != RNP_SUCCESS
        || rnp_op_encrypt_set_aead(op, "None") != RNP_SUCCESS
        || rnp_op_encrypt_set_hash(op, RNP_ALGNAME_SHA256) != RNP_SUCCESS
        || rnp_op_encrypt_set_armor(op, false) != RNP_SUCCESS
        || rnp_op_encrypt_execute(op) != RNP_SUCCESS) {
        set(error, "encryption failed");
        return std::nullopt;
    }
    return out.bytes();
}

std::optional<QByteArray> IdentityKey::encryptToSelf(const QByteArray& data, QString* error) const {
    auto ffi = opRing(m_secret, m_fingerprint, {}, error);
    if (!ffi) return std::nullopt;
    Input in(data);
    Output out;
    rnp_op_encrypt_t op = nullptr;
    if (!in.h || !out.h || rnp_op_encrypt_create(&op, ffi->h, in.h, out.h) != RNP_SUCCESS) {
        set(error, "encryption failed");
        return std::nullopt;
    }
    std::unique_ptr<rnp_op_encrypt_st, decltype(&rnp_op_encrypt_destroy)> guard(op, &rnp_op_encrypt_destroy);
    Key me = locate(ffi->h, m_fingerprint);
    if (!me.h || rnp_op_encrypt_add_recipient(op, me.h) != RNP_SUCCESS
        || rnp_op_encrypt_set_cipher(op, RNP_ALGNAME_AES_256) != RNP_SUCCESS
        || rnp_op_encrypt_set_aead(op, "None") != RNP_SUCCESS
        || rnp_op_encrypt_set_armor(op, false) != RNP_SUCCESS
        || rnp_op_encrypt_execute(op) != RNP_SUCCESS) {
        set(error, "encryption failed");
        return std::nullopt;
    }
    return out.bytes();
}

std::optional<Opened> IdentityKey::decrypt(const QByteArray& message, const PublicKey* sender, QString* error) const {
    QList<const PublicKey*> others;
    if (sender) others << sender;
    auto ffi = opRing(m_secret, m_fingerprint, others, error);
    if (!ffi) return std::nullopt;

    Input in(message);
    Output out;
    rnp_op_verify_t op = nullptr;
    if (!in.h || !out.h || rnp_op_verify_create(&op, ffi->h, in.h, out.h) != RNP_SUCCESS) {
        set(error, "decryption failed");
        return std::nullopt;
    }
    std::unique_ptr<rnp_op_verify_st, decltype(&rnp_op_verify_destroy)> guard(op, &rnp_op_verify_destroy);
    // Signatures are judged below, against the sender's key only.
    rnp_op_verify_set_flags(op, RNP_VERIFY_IGNORE_SIGS_ON_DECRYPT);
    if (rnp_op_verify_execute(op) != RNP_SUCCESS) {
        set(error, "not encrypted to this key, or damaged");
        return std::nullopt;
    }

    // Only ever accept data that was encrypted and integrity-checked.
    Buffer mode;
    bool valid = false;
    if (rnp_op_verify_get_protection_info(op, &mode.p, nullptr, &valid) != RNP_SUCCESS || !valid
        || !(mode.str() == "cfb-mdc" || mode.str().startsWith("aead"))) {
        set(error, "the message is not encrypted with integrity protection");
        return std::nullopt;
    }

    Opened res;
    res.data = out.bytes(true);
    if (sender) {
        res.verified = Verified::No;
        size_t n = 0;
        rnp_op_verify_get_signature_count(op, &n);
        for (size_t i = 0; i < n; ++i) {
            rnp_op_verify_signature_t sig = nullptr;
            if (rnp_op_verify_get_signature_at(op, i, &sig) != RNP_SUCCESS) continue;
            if (rnp_op_verify_signature_get_status(sig) != RNP_SUCCESS) continue;
            rnp_key_handle_t k = nullptr;
            if (rnp_op_verify_signature_get_key(sig, &k) != RNP_SUCCESS || !k) continue;
            Key signer(k);
            if (primaryFingerprintOf(signer.h) == sender->fingerprint) { res.verified = Verified::Yes; break; }
        }
    }
    return res;
}

// ── Chat ────────────────────────────────────────────────────────────────────

std::optional<QString> IdentityKey::encryptChat(const QString& text, const QList<PublicKey>& recipients,
                                                QString* error) const {
    const auto pgp = encryptAndSign(text.toUtf8(), recipients, error);
    if (!pgp) return std::nullopt;
    const QJsonObject env{{"v", 2}, {"pgp", QString::fromLatin1(pgp->toBase64())}};
    return QString::fromUtf8(QJsonDocument(env).toJson(QJsonDocument::Compact));
}

std::optional<IdentityKey::ChatText> IdentityKey::decryptChat(const QString& content, const PublicKey* sender,
                                                              QString* error) const {
    const QJsonDocument doc = QJsonDocument::fromJson(content.toUtf8());
    const QJsonObject o = doc.object();
    if (!doc.isObject() || o.value("v").toInt() != 2 || !o.value("pgp").isString()) {
        set(error, "not an end-to-end encrypted message");
        return std::nullopt;
    }
    const auto bin = QByteArray::fromBase64Encoding(o.value("pgp").toString().toLatin1(),
                                                    QByteArray::AbortOnBase64DecodingErrors);
    if (!bin || bin.decoded.isEmpty()) { set(error, "damaged message"); return std::nullopt; }
    auto opened = decrypt(bin.decoded, sender, error);
    if (!opened) return std::nullopt;
    ChatText out{textFromLiteral(opened->data), opened->verified};
    wipe(opened->data);
    return out;
}

// ── Mail ────────────────────────────────────────────────────────────────────

std::optional<MailBody> IdentityKey::openMail(const QString& armored, QString* error) const {
    auto opened = decrypt(armored.toUtf8(), nullptr, error);
    if (!opened) return std::nullopt;
    const QJsonDocument doc = QJsonDocument::fromJson(textFromLiteral(opened->data).toUtf8());
    wipe(opened->data);
    if (!doc.isObject()) { set(error, "the sealed message is damaged"); return std::nullopt; }
    const QJsonObject o = doc.object();
    MailBody body;
    if (o.value("text").isString()) body.text = o.value("text").toString();
    if (o.value("html").isString()) body.html = o.value("html").toString();
    return body;
}

}  // namespace e2ee
