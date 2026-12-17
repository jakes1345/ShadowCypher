#pragma once
#include <QByteArray>
#include <QHash>
#include <QHostAddress>
#include <QList>
#include <QString>
#include <optional>

namespace shadow {

// A router advertisement (ICMPv6 type 134, RFC 4861): an IPv6 router telling
// the network "send your traffic through me", often with DNS servers (RFC 8106).
struct RouterAdvert {
    QHostAddress   source;        // the link-local address it came from
    QByteArray     mac;           // source link-layer option, if present
    quint16        lifetime = 0;  // seconds it offers to be the default router; 0 means "not a default router"
    QList<QHostAddress> dns;      // RDNSS
    QList<QString> prefixes;      // "2001:db8:1::/64"
};

// The ICMPv6 message (from the type byte on, as a raw ICMPv6 socket gives it).
std::optional<RouterAdvert> parseRouterAdvert(const QByteArray& icmp, const QHostAddress& source);

// Rogue IPv6 routers. Every device with IPv6 on (nearly all of them) listens
// to router advertisements, so a device that starts sending them can become
// the IPv6 router or DNS server for the whole network, even on a network that
// does not use IPv6 itself. Attack tools that do this to take over DNS for a
// network are widely used.
//
// The routers heard during the first look at the network, or remembered from
// an earlier run, are the network's own. After that:
//  - rogue_router (high): a new device advertises itself as a router or DNS server;
//  - router_dns_changed (medium): a known router starts naming different DNS servers.
class RaWatch {
public:
    struct Finding {
        QString type;
        QString severity;
        QString subject;
        QString description;
    };
    struct Router {
        QHostAddress source;
        QByteArray   mac;
        QStringList  dns;
        qint64       lastSeen = 0;
    };

    static constexpr qint64 kBaselineMs = 10 * 60 * 1000;
    static constexpr qint64 kRepeatMs   = 30 * 60 * 1000;

    explicit RaWatch(qint64 startedMs, QByteArray ownMac = {});
    void restore(const QList<Router>& known);
    QList<Finding> observe(const RouterAdvert& ra, qint64 nowMs);
    QList<Router> routers() const { return m_routers.values(); }

private:
    qint64                  m_started;
    QByteArray              m_ownMac;
    bool                    m_restored = false;
    QHash<QString, Router>  m_routers;    // by source address
    QHash<QString, qint64>  m_reported;
};

}  // namespace shadow
