#pragma once
#include <QObject>
#include <QString>
#include <functional>
#include <memory>
#include "Pgp.h"

// The signed-in user's identity key for this run of the app.
//
// The desktop app signs in with an API key, which on its own can't fetch the
// locked key. To unlock it, the user types their account password once:
//   1. GET  /v1/auth/kdf?handle=   the account's Argon2id parameters
//   2. Argon2id + HKDF here        → login secret and kek (IdentityKdf.h)
//   3. POST /v1/identity/me/locked with the login secret → the locked key
//   4. the kek unlocks it here
// The password and the kek never leave this computer and are never stored;
// the unlocked key lives in memory until the app quits or the user signs out.
class IdentitySession : public QObject {
    Q_OBJECT
public:
    static IdentitySession* instance();

    const e2ee::IdentityKey* key() const { return m_key.get(); }
    bool isUnlocked() const { return m_key != nullptr; }
    QString userId() const { return m_userId; }
    QString handle() const { return m_handle; }

    using Done = std::function<void(bool ok, QString error)>;

    // Reads the signed-in account's id and handle (GET /v1/me), once.
    void loadAccount(QObject* ctx, Done cb);

    // Unlocks the key with the account password. `cb` gets a message for the
    // user on failure.
    void unlock(const QString& password, QObject* ctx, Done cb);

    // Forgets the unlocked key.
    void lock();

signals:
    void unlockedChanged(bool unlocked);

private:
    explicit IdentitySession(QObject* parent = nullptr);
    std::shared_ptr<e2ee::IdentityKey> m_key;
    QString m_userId;
    QString m_handle;
    bool m_busy = false;
    int m_generation = 0;   // bumped on sign-out, so late replies are dropped
};
