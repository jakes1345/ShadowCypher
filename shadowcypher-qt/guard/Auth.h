#pragma once
#include <QByteArray>
#include <QHash>
#include <QObject>
#include <QString>
#include <functional>

// Who may use the dashboard: the owner, with a password.
//
// Before a password is set the dashboard asks for a setup code, which the box
// shows on its screen (HDMI), writes to its log and, on the Raspberry Pi
// image, to shadowcypher-setup.txt on the SD card's boot partition. Without
// it, whoever reached the page first on the network could make themselves
// the owner.
//
// Passwords are stored as PBKDF2-HMAC-SHA256 with 600,000 rounds (OWASP's
// figure for that hash) and a random salt; the hashing runs off the main
// thread so a login never holds up DNS. Sessions are random 256-bit tokens
// kept in memory (only their SHA-256), valid for twelve hours; a restart
// signs everyone out. After five wrong passwords from one address, that
// address waits a minute, doubling with each further miss up to an hour.
class DashboardAuth : public QObject {
    Q_OBJECT
public:
    using Clock = std::function<qint64()>;   // ms
    enum class Result { Ok, Wrong, Locked, TooShort, BadCode, Busy, AlreadySet, NotSet };
    using Done = std::function<void(Result, const QByteArray& token, int waitSeconds)>;

    static constexpr int    kMinLength     = 10;
    static constexpr int    kIterations    = 600000;
    static constexpr qint64 kSessionMs     = 12LL * 60 * 60 * 1000;
    static constexpr int    kFreeAttempts  = 5;

    // path: where the password hash is kept. codePaths: where to write the
    // setup code while no password is set (the first one is also read back,
    // so the code stays the same across restarts).
    DashboardAuth(QString path, QStringList codePaths, QObject* parent = nullptr, Clock clock = {},
                  int iterations = kIterations);

    bool    hasPassword() const { return !m_hash.isEmpty(); }
    QString setupCode() const { return m_code; }

    void setup(const QString& code, const QString& password, const QString& client, Done done);
    void login(const QString& password, const QString& client, Done done);
    void changePassword(const QByteArray& token, const QString& current, const QString& next, Done done);
    bool valid(const QByteArray& token) const;
    void logout(const QByteArray& token);

    static QString makeCode();   // "K7QM-4XPA": no 0, O, 1, I or L to misread

private:
    using Hashed = std::function<void(const QByteArray& hash)>;
    void hashAsync(const QString& password, const QByteArray& salt, int iterations, Hashed then);
    bool locked(const QString& client, int* waitSeconds) const;
    void failed(const QString& client);
    QByteArray newSession();
    void save();
    qint64 now() const;

    QString     m_path;
    QStringList m_codePaths;
    Clock       m_clock;
    int         m_iterations;
    QByteArray  m_salt, m_hash;
    QString     m_code;
    bool        m_busy = false;

    QHash<QByteArray, qint64> m_sessions;   // SHA-256 of the token → expiry
    struct Misses { int count = 0; qint64 until = 0; };
    QHash<QString, Misses> m_misses;
};
