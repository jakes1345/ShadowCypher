#pragma once
#include "Blocklist.h"
#include "DnsMessage.h"
#include <QDateTime>
#include <QHash>
#include <QHostAddress>
#include <QJsonArray>
#include <QJsonObject>
#include <QList>
#include <QObject>
#include <QQueue>
#include <QUrl>
#include <functional>

class QNetworkAccessManager;
class QTcpServer;
class QUdpSocket;

namespace shadow {

// Where the blocker sends the lookups it does not answer itself.
class DnsUpstream {
public:
    // reply is a DNS response, or empty with error saying why there is none.
    using Done = std::function<void(const QByteArray& reply, const QString& error)>;
    virtual ~DnsUpstream() = default;
    virtual void resolve(const QByteArray& query, Done done) = 0;
    virtual QString describe() const = 0;
};

// DNS over HTTPS (RFC 8484): each lookup is a POST of the query to the
// resolver's URL, so neither the internet provider nor anyone else on the
// path sees which names are looked up. Resolvers are tried in order; the
// next one is used when one fails or takes longer than timeoutMs.
class DohUpstream : public QObject, public DnsUpstream {
    Q_OBJECT
public:
    explicit DohUpstream(QList<QUrl> resolvers, int timeoutMs = 5000, QObject* parent = nullptr);
    void    resolve(const QByteArray& query, Done done) override;
    QString describe() const override;
    QList<QUrl> resolvers() const { return m_resolvers; }

private:
    void attempt(QByteArray query, int index, Done done, QString errors);
    QNetworkAccessManager* m_net;
    QList<QUrl>            m_resolvers;
    int                    m_timeoutMs;
};

// Plain DNS over UDP to one server: only for names that belong to the home
// network (the router's own names for its devices), which no outside resolver
// can answer and which should not leave the network anyway.
class UdpUpstream : public QObject, public DnsUpstream {
    Q_OBJECT
public:
    explicit UdpUpstream(QHostAddress server, quint16 port = 53, int timeoutMs = 3000, QObject* parent = nullptr);
    void    resolve(const QByteArray& query, Done done) override;
    QString describe() const override;
    QHostAddress server() const { return m_server; }

private:
    QHostAddress m_server;
    quint16      m_port;
    int          m_timeoutMs;
};

// The network-wide ad and tracker blocker: a DNS server for the home network.
// Devices that use it as their DNS server get "no such address" for every name
// on the block lists, so the ad or tracker never loads; everything else is
// looked up through the encrypted upstream and cached.
//
// It also:
//  - blocks a name that is an alias (CNAME) of a blocked one, which is how
//    trackers hide behind a site's own name;
//  - answers the "is DNS-over-HTTPS allowed here" probes from Firefox and
//    Apple's iCloud Private Relay with "no", so those devices keep using it;
//  - keeps names of the home network (single names, .local, .lan, .home.arpa,
//    reverse lookups of private addresses) away from the internet: they go to
//    the router when one is set, and are refused otherwise;
//  - only answers devices on private addresses, so it cannot be used as an
//    open resolver from the internet.
//
// What it records stays in memory: totals, counts per device, the most-blocked
// names and the last few hundred lookups. Nothing is written to disk.
class DnsFilter : public QObject {
    Q_OBJECT
public:
    using Clock = std::function<qint64()>;   // milliseconds

    DnsFilter(const Blocklist* blocklist, DnsUpstream* upstream, QObject* parent = nullptr,
              Clock clock = {});

    // Names of the home network go here; without one they are refused.
    void setLocalUpstream(DnsUpstream* local) { m_local = local; }
    void setBlocklist(const Blocklist* blocklist) { m_blocklist = blocklist; }
    void setBlockingEnabled(bool on) { m_blocking = on; }
    bool blockingEnabled() const { return m_blocking; }

    // UDP and TCP on the same address and port. port 0 picks a free one (tests).
    bool    listen(const QHostAddress& address, quint16 port);
    quint16 port() const { return m_port; }
    QString errorString() const { return m_error; }

    // Answers one query from client; reply is called exactly once, possibly
    // before this returns. Over UDP the reply is cut to what the asker said
    // it can take, with the TC bit set so it asks again over TCP. An empty
    // reply means send nothing.
    void handle(const QByteArray& wire, const QHostAddress& client, bool overTcp,
                std::function<void(const QByteArray&)> reply);

    static bool isLocalClient(const QHostAddress& address);
    // Whether a name belongs to the home network rather than the internet.
    static bool isHomeName(const QByteArray& name);

    QJsonObject stats() const;
    QJsonArray  recent() const;
    void        clearCache();

    static constexpr int kCacheMax     = 20000;
    static constexpr int kRecentMax    = 300;
    static constexpr int kPendingMax   = 2000;
    static constexpr int kTopMax       = 5000;
    static constexpr quint32 kTtlCap   = 86400;

private:
    struct CacheEntry {
        QByteArray response;   // with ID 0
        qint64     storedMs = 0;
        quint32    ttl = 0;
    };
    struct Waiter {
        dns::Query query;
        int        maxSize;
        QString    client;
        std::function<void(const QByteArray&)> reply;
    };
    enum class Outcome { Blocked, Cached, Forwarded, Local, Refused, Failed };

    void onUdp();
    void onTcp();
    void forward(const dns::Query& q, const QString& client, int maxSize,
                 std::function<void(const QByteArray&)> reply);
    void finish(const QByteArray& key, const QByteArray& response, const QString& error);
    // The first name in the answer's CNAME chain that is blocked, if any.
    std::optional<QByteArray> blockedAlias(const QByteArray& response, QString* source) const;
    void note(const QString& client, const QByteArray& name, quint16 type, Outcome outcome,
              const QString& source = {});
    static QByteArray cacheKey(const dns::Query& q);
    qint64 now() const { return m_clock ? m_clock() : QDateTime::currentMSecsSinceEpoch(); }

    const Blocklist* m_blocklist;
    DnsUpstream*     m_upstream;
    DnsUpstream*     m_local = nullptr;
    Clock            m_clock;
    bool             m_blocking = true;

    QUdpSocket* m_udp = nullptr;
    QTcpServer* m_tcp = nullptr;
    quint16     m_port = 0;
    QString     m_error;

    QHash<QByteArray, CacheEntry>    m_cache;
    QQueue<QByteArray>               m_cacheOrder;
    QHash<QByteArray, QList<Waiter>> m_pending;
    int                              m_pendingCount = 0;

    struct ClientStats { qint64 queries = 0; qint64 blocked = 0; qint64 lastSeenMs = 0; };
    struct Entry { qint64 atMs; QString client; QByteArray name; quint16 type; Outcome outcome; QString source; };
    qint64 m_total = 0, m_blocked = 0, m_cached = 0, m_forwarded = 0, m_failed = 0, m_refused = 0;
    qint64 m_startedMs = 0;
    QHash<QString, ClientStats>  m_clients;
    QHash<QByteArray, qint64>    m_topBlocked;
    QQueue<Entry>                m_recent;
};

}  // namespace shadow
