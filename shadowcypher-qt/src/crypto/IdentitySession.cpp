#include "IdentitySession.h"
#include "IdentityKdf.h"
#include "../api/ApiClient.h"
#include <QFutureWatcher>
#include <QJsonObject>
#include <QPointer>
#include <QUrl>
#include <QtConcurrent/QtConcurrent>
#include <openssl/crypto.h>

namespace {

struct Derived {
    std::optional<identitykdf::Secrets> secrets;
    QString error;
};

struct Unlocked {
    std::shared_ptr<e2ee::IdentityKey> key;
    QString error;
};

// Runs `work` on a worker thread and hands its result to `done` on this thread.
template <typename T, typename Work, typename Then>
void runAsync(QObject* owner, Work work, Then done) {
    auto* watcher = new QFutureWatcher<T>(owner);
    QObject::connect(watcher, &QFutureWatcher<T>::finished, owner, [watcher, done]() {
        done(watcher->result());
        watcher->deleteLater();
    });
    watcher->setFuture(QtConcurrent::run(std::move(work)));
}

}  // namespace

IdentitySession* IdentitySession::instance() {
    static IdentitySession* s = new IdentitySession(qApp);
    return s;
}

IdentitySession::IdentitySession(QObject* parent) : QObject(parent) {
    if (auto* api = ApiClient::instance()) {
        // Another account, or signed out: drop everything from the last one.
        connect(api, &ApiClient::apiKeyChanged, this, [this]() {
            ++m_generation;
            m_userId.clear();
            m_handle.clear();
            m_busy = false;
            lock();
        });
    }
}

void IdentitySession::lock() {
    const bool was = m_key != nullptr;
    m_key.reset();
    if (was) emit unlockedChanged(false);
}

void IdentitySession::loadAccount(QObject* ctx, Done cb) {
    if (!m_userId.isEmpty() && !m_handle.isEmpty()) { cb(true, {}); return; }
    auto* api = ApiClient::instance();
    if (!api || !api->isAuthenticated()) { cb(false, QStringLiteral("Sign in first.")); return; }
    const int gen = m_generation;
    QPointer<QObject> guard(ctx);
    api->get("/v1/me", this, [this, gen, guard, cb](bool ok, QJsonDocument doc, int status) {
        if (gen != m_generation || !guard) return;
        if (!ok) { cb(false, QString("Couldn't read your account (HTTP %1).").arg(status)); return; }
        m_userId = doc.object().value("id").toString();
        m_handle = doc.object().value("handle").toString().toLower();
        cb(!m_userId.isEmpty() && !m_handle.isEmpty(), QStringLiteral("Couldn't read your account."));
    });
}

void IdentitySession::unlock(const QString& password, QObject* ctx, Done cb) {
    if (m_key) { cb(true, {}); return; }
    if (m_busy) { cb(false, QStringLiteral("Already unlocking. Wait a moment.")); return; }
    if (password.isEmpty()) { cb(false, QStringLiteral("Enter your account password.")); return; }
    m_busy = true;
    const int gen = m_generation;
    QPointer<QObject> guard(ctx);
    auto finish = [this, gen, guard, cb](bool ok, const QString& error) {
        if (gen != m_generation) return;
        m_busy = false;
        if (guard) cb(ok, error);
    };

    loadAccount(this, [this, password, gen, finish](bool ok, QString error) {
        if (gen != m_generation) return;
        if (!ok) { finish(false, error); return; }
        auto* api = ApiClient::instance();
        api->get("/v1/auth/kdf?handle=" + QUrl::toPercentEncoding(m_handle), this,
                 [this, password, gen, finish](bool ok, QJsonDocument doc, int status) {
            if (gen != m_generation) return;
            if (!ok) {
                finish(false, status == 0 ? QStringLiteral("Can't reach ShadowCypher right now. Try again in a moment.")
                                          : QString("Couldn't read your sign-in settings (HTTP %1).").arg(status));
                return;
            }
            const QJsonObject kdf = doc.object();
            if (kdf.value("v").toInt() != 1) {
                // A v0 account has no split password and no key yet. Only the web app
                // sends a password, and it upgrades the account at the next sign-in.
                finish(false, QStringLiteral("Your account doesn't have an encryption key yet. Sign in once at "
                                             "shadowcypher.site/app to create it, then unlock it here."));
                return;
            }
            runAsync<Derived>(this, [password, kdf]() {
                Derived d;
                d.secrets = identitykdf::deriveSecrets(password, kdf, &d.error);
                return d;
            }, [this, gen, finish](Derived d) {
                if (gen != m_generation) return;
                if (!d.secrets) { finish(false, "Couldn't derive your key: " + d.error); return; }
                // The one remaining copy of the kek, wiped once the key is unlocked (or not).
                auto kek = std::make_shared<QByteArray>(d.secrets->kek);
                auto wipeKek = [kek]() { if (!kek->isEmpty()) OPENSSL_cleanse(kek->data(), size_t(kek->size())); kek->clear(); };
                ApiClient::instance()->post(
                    "/v1/identity/me/locked",
                    QJsonObject{{"login_secret", QString::fromLatin1(d.secrets->loginSecret)}}, this,
                    [this, gen, finish, kek, wipeKek](bool ok, QJsonDocument doc, int status) {
                        if (gen != m_generation) { wipeKek(); return; }
                        const QString code = doc.object().value("error").toString();
                        if (!ok) {
                            wipeKek();
                            QString msg;
                            if (code == "wrong_password") msg = QStringLiteral("That password is not right.");
                            else if (code == "no_identity")
                                msg = QStringLiteral("Your account doesn't have an encryption key yet. Sign in once at "
                                                     "shadowcypher.site/app to create it.");
                            else if (status == 429) msg = QStringLiteral("Too many tries. Wait a while and try again.");
                            else if (status == 0) msg = QStringLiteral("Can't reach ShadowCypher right now. Try again in a moment.");
                            else msg = QString("Couldn't fetch your key (%1).").arg(code.isEmpty() ? QString::number(status) : code);
                            finish(false, msg);
                            return;
                        }
                        const QByteArray locked = doc.object().value("encrypted_private_key").toString().toUtf8();
                        const QString stated = doc.object().value("fingerprint").toString();
                        runAsync<Unlocked>(this, [locked, kek]() {
                            Unlocked u;
                            u.key = std::shared_ptr<e2ee::IdentityKey>(e2ee::IdentityKey::unlock(locked, *kek, &u.error));
                            return u;
                        }, [this, gen, finish, stated, wipeKek](Unlocked u) {
                            wipeKek();
                            if (gen != m_generation) return;
                            if (!u.key) { finish(false, u.error); return; }
                            if (!stated.isEmpty() && u.key->fingerprint() != stated.toLower()) {
                                finish(false, QStringLiteral("The server sent a key that doesn't match your fingerprint."));
                                return;
                            }
                            m_key = std::move(u.key);
                            finish(true, {});
                            emit unlockedChanged(true);
                        });
                    });
            });
        });
    });
}
