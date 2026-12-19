#include "Auth.h"
#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QRandomGenerator>
#include <QSaveFile>
#include <QThreadPool>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/rand.h>

namespace {

QByteArray randomBytes(int n) {
    QByteArray b(n, Qt::Uninitialized);
    if (RAND_bytes(reinterpret_cast<unsigned char*>(b.data()), n) != 1) {
        // RAND_bytes only fails when the system has no randomness; Qt's source is the same kernel one.
        for (char& c : b) c = char(QRandomGenerator::system()->bounded(256));
    }
    return b;
}

QByteArray pbkdf2(const QByteArray& password, const QByteArray& salt, int iterations) {
    QByteArray out(32, Qt::Uninitialized);
    PKCS5_PBKDF2_HMAC(password.constData(), int(password.size()),
                      reinterpret_cast<const unsigned char*>(salt.constData()), int(salt.size()), iterations,
                      EVP_sha256(), int(out.size()), reinterpret_cast<unsigned char*>(out.data()));
    return out;
}

bool sameBytes(const QByteArray& a, const QByteArray& b) {
    return a.size() == b.size() && CRYPTO_memcmp(a.constData(), b.constData(), size_t(a.size())) == 0;
}

QByteArray sessionKey(const QByteArray& token) {
    return QCryptographicHash::hash(token, QCryptographicHash::Sha256);
}

}  // namespace

QString DashboardAuth::makeCode() {
    static const char alphabet[] = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";   // 31 letters and digits
    const QByteArray raw = randomBytes(8);
    QString code;
    for (int i = 0; i < 8; ++i) {
        if (i == 4) code += QLatin1Char('-');
        code += QLatin1Char(alphabet[quint8(raw[i]) % 31]);
    }
    return code;
}

DashboardAuth::DashboardAuth(QString path, QStringList codePaths, QObject* parent, Clock clock, int iterations)
    : QObject(parent), m_path(std::move(path)), m_codePaths(std::move(codePaths)), m_clock(std::move(clock)),
      m_iterations(iterations) {
    QFile f(m_path);
    if (f.open(QIODevice::ReadOnly)) {
        const QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
        m_salt = QByteArray::fromBase64(o.value(QStringLiteral("salt")).toString().toLatin1());
        m_hash = QByteArray::fromBase64(o.value(QStringLiteral("hash")).toString().toLatin1());
        m_iterations = o.value(QStringLiteral("iterations")).toInt(m_iterations);
        if (m_salt.isEmpty() || m_hash.size() != 32) m_hash.clear();
    }
    if (hasPassword()) {
        for (const QString& p : std::as_const(m_codePaths)) QFile::remove(p);
        return;
    }
    if (!m_codePaths.isEmpty()) {
        QFile existing(m_codePaths.first());
        if (existing.open(QIODevice::ReadOnly)) m_code = QString::fromLatin1(existing.readAll()).trimmed();
    }
    if (m_code.size() != 9) m_code = makeCode();
    for (const QString& p : std::as_const(m_codePaths)) {
        QDir().mkpath(QFileInfo(p).absolutePath());
        QSaveFile out(p);
        if (!out.open(QIODevice::WriteOnly)) continue;
        out.write(m_code.toLatin1() + '\n');
        if (out.commit()) QFile::setPermissions(p, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    }
}

qint64 DashboardAuth::now() const {
    return m_clock ? m_clock() : QDateTime::currentMSecsSinceEpoch();
}

void DashboardAuth::hashAsync(const QString& password, const QByteArray& salt, int iterations, Hashed then) {
    m_busy = true;
    QPointer<DashboardAuth> self(this);
    const QByteArray pw = password.toUtf8();
    QThreadPool::globalInstance()->start([self, pw, salt, iterations, then]() {
        const QByteArray h = pbkdf2(pw, salt, iterations);
        if (!self) return;
        QMetaObject::invokeMethod(self.data(), [self, h, then]() {
            if (!self) return;
            self->m_busy = false;
            then(h);
        }, Qt::QueuedConnection);
    });
}

bool DashboardAuth::locked(const QString& client, int* waitSeconds) const {
    const auto it = m_misses.constFind(client);
    if (it == m_misses.constEnd() || it->until <= now()) return false;
    if (waitSeconds) *waitSeconds = int((it->until - now() + 999) / 1000);
    return true;
}

void DashboardAuth::failed(const QString& client) {
    Misses& m = m_misses[client];
    ++m.count;
    if (m.count >= kFreeAttempts) {
        const int doublings = std::min(m.count - kFreeAttempts, 6);   // 1, 2, 4 ... 64 minutes, then an hour
        m.until = now() + std::min<qint64>(60'000LL << doublings, 3'600'000LL);
    }
}

QByteArray DashboardAuth::newSession() {
    const QByteArray token = randomBytes(32).toBase64(QByteArray::Base64UrlEncoding | QByteArray::OmitTrailingEquals);
    // Expired sessions go whenever a new one is made.
    const qint64 t = now();
    for (auto it = m_sessions.begin(); it != m_sessions.end();) it = it.value() <= t ? m_sessions.erase(it) : std::next(it);
    m_sessions.insert(sessionKey(token), t + kSessionMs);
    return token;
}

bool DashboardAuth::valid(const QByteArray& token) const {
    if (token.isEmpty()) return false;
    const auto it = m_sessions.constFind(sessionKey(token));
    return it != m_sessions.constEnd() && it.value() > now();
}

void DashboardAuth::logout(const QByteArray& token) {
    m_sessions.remove(sessionKey(token));
}

void DashboardAuth::save() {
    QSaveFile f(m_path);
    if (!f.open(QIODevice::WriteOnly)) return;
    f.write(QJsonDocument(QJsonObject{{QStringLiteral("algorithm"), QStringLiteral("pbkdf2-hmac-sha256")},
                                      {QStringLiteral("iterations"), m_iterations},
                                      {QStringLiteral("salt"), QString::fromLatin1(m_salt.toBase64())},
                                      {QStringLiteral("hash"), QString::fromLatin1(m_hash.toBase64())}})
                .toJson());
    if (f.commit()) QFile::setPermissions(m_path, QFileDevice::ReadOwner | QFileDevice::WriteOwner);
}

void DashboardAuth::setup(const QString& code, const QString& password, const QString& client, Done done) {
    int wait = 0;
    if (hasPassword()) return done(Result::AlreadySet, {}, 0);
    if (locked(client, &wait)) return done(Result::Locked, {}, wait);
    const QString given = code.trimmed().toUpper().remove(QLatin1Char(' '));
    const QByteArray a = given.toLatin1(), b = m_code.toLatin1();
    if (!sameBytes(a, b)) {
        failed(client);
        return done(Result::BadCode, {}, 0);
    }
    if (password.size() < kMinLength) return done(Result::TooShort, {}, 0);
    if (m_busy) return done(Result::Busy, {}, 0);
    const QByteArray salt = randomBytes(16);
    QPointer<DashboardAuth> self(this);
    hashAsync(password, salt, m_iterations, [self, salt, done](const QByteArray& h) {
        if (!self) return;
        if (self->hasPassword()) return done(Result::AlreadySet, {}, 0);   // someone else finished first
        self->m_salt = salt;
        self->m_hash = h;
        self->save();
        for (const QString& p : std::as_const(self->m_codePaths)) QFile::remove(p);
        self->m_code.clear();
        self->m_misses.clear();
        done(Result::Ok, self->newSession(), 0);
    });
}

void DashboardAuth::login(const QString& password, const QString& client, Done done) {
    int wait = 0;
    if (!hasPassword()) return done(Result::NotSet, {}, 0);
    if (locked(client, &wait)) return done(Result::Locked, {}, wait);
    if (m_busy) return done(Result::Busy, {}, 0);
    QPointer<DashboardAuth> self(this);
    hashAsync(password, m_salt, m_iterations, [self, client, done](const QByteArray& h) {
        if (!self) return;
        if (!sameBytes(h, self->m_hash)) {
            self->failed(client);
            int w = 0;
            const bool nowLocked = self->locked(client, &w);
            return done(nowLocked ? Result::Locked : Result::Wrong, {}, w);
        }
        self->m_misses.remove(client);
        done(Result::Ok, self->newSession(), 0);
    });
}

void DashboardAuth::changePassword(const QByteArray& token, const QString& current, const QString& next, Done done) {
    if (!valid(token)) return done(Result::Wrong, {}, 0);
    if (next.size() < kMinLength) return done(Result::TooShort, {}, 0);
    if (m_busy) return done(Result::Busy, {}, 0);
    QPointer<DashboardAuth> self(this);
    hashAsync(current, m_salt, m_iterations, [self, next, done](const QByteArray& h) {
        if (!self) return;
        if (!sameBytes(h, self->m_hash)) return done(Result::Wrong, {}, 0);
        const QByteArray salt = randomBytes(16);
        self->hashAsync(next, salt, self->m_iterations, [self, salt, done](const QByteArray& h2) {
            if (!self) return;
            self->m_salt = salt;
            self->m_hash = h2;
            self->save();
            // Every other session ends with the old password.
            self->m_sessions.clear();
            done(Result::Ok, self->newSession(), 0);
        });
    });
}
