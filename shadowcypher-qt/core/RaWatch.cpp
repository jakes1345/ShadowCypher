#include "RaWatch.h"
#include "ArpWatch.h"

namespace shadow {

std::optional<RouterAdvert> parseRouterAdvert(const QByteArray& icmp, const QHostAddress& source) {
    // type, code, checksum, hop limit, flags, router lifetime, reachable, retrans: 16 bytes.
    if (icmp.size() < 16 || quint8(icmp[0]) != 134 || quint8(icmp[1]) != 0) return std::nullopt;
    RouterAdvert ra;
    ra.source   = source;
    ra.lifetime = quint16((quint8(icmp[6]) << 8) | quint8(icmp[7]));
    int at = 16;
    while (at + 2 <= icmp.size()) {
        const int type = quint8(icmp[at]);
        const int len  = quint8(icmp[at + 1]) * 8;   // in units of 8 bytes
        if (len == 0 || at + len > icmp.size()) return std::nullopt;   // RFC 4861 4.6: zero length is invalid
        if (type == 1 && len >= 8) {
            ra.mac = icmp.mid(at + 2, 6);
        } else if (type == 3 && len == 32) {
            const int prefixLen = quint8(icmp[at + 2]);
            Q_IPV6ADDR addr;
            for (int i = 0; i < 16; ++i) addr[i] = quint8(icmp[at + 16 + i]);
            ra.prefixes.append(QHostAddress(addr).toString() + QLatin1Char('/') + QString::number(prefixLen));
        } else if (type == 25 && len >= 24) {
            for (int off = at + 8; off + 16 <= at + len; off += 16) {
                Q_IPV6ADDR addr;
                for (int i = 0; i < 16; ++i) addr[i] = quint8(icmp[off + i]);
                ra.dns.append(QHostAddress(addr));
            }
        }
        at += len;
    }
    return ra;
}

RaWatch::RaWatch(qint64 startedMs, QByteArray ownMac) : m_started(startedMs), m_ownMac(std::move(ownMac)) {}

void RaWatch::restore(const QList<Router>& known) {
    for (const Router& r : known) m_routers.insert(r.source.toString(), r);
    m_restored = !m_routers.isEmpty();
}

QList<RaWatch::Finding> RaWatch::observe(const RouterAdvert& ra, qint64 now) {
    QList<Finding> out;
    if (!m_ownMac.isEmpty() && ra.mac == m_ownMac) return out;
    QStringList dns;
    for (const QHostAddress& a : ra.dns) dns.append(a.toString());
    dns.sort();
    const QString key = ra.source.toString();
    const QString who = ra.mac.size() == 6 ? QStringLiteral("%1 (%2)").arg(key, macText(ra.mac)) : key;
    const bool baselined = m_restored || now - m_started >= kBaselineMs;
    auto report = [&](const QString& k) {
        const auto it = m_reported.constFind(k);
        if (it != m_reported.constEnd() && now - it.value() < kRepeatMs) return false;
        m_reported.insert(k, now);
        return true;
    };

    const auto it = m_routers.find(key);
    if (it == m_routers.end()) {
        // An advertisement that offers nothing (not a router, no DNS) cannot take anything over.
        const bool offersSomething = ra.lifetime > 0 || !dns.isEmpty();
        if (!baselined || !offersSomething) {
            if (!baselined) m_routers.insert(key, Router{ra.source, ra.mac, dns, now});
            return out;
        }
        if (report(QStringLiteral("new/") + key)) {
            QString what = QStringLiteral("A new device, %1, is announcing itself to the network").arg(who);
            if (ra.lifetime > 0) what += QStringLiteral(" as an IPv6 router");
            if (!dns.isEmpty())
                what += (ra.lifetime > 0 ? QStringLiteral(" and") : QString()) +
                        QStringLiteral(" naming %1 as DNS").arg(dns.join(QStringLiteral(", ")));
            what += QStringLiteral(". Devices with IPv6 on may start sending traffic or DNS lookups to it. If you "
                                   "did not add a router, unplug what has this address.");
            out.append({QStringLiteral("rogue_router"), QStringLiteral("high"), key, what});
        }
        return out;
    }

    Router& r = it.value();
    r.lastSeen = now;
    if (!dns.isEmpty() && dns != r.dns) {
        if (baselined && !r.dns.isEmpty() && report(QStringLiteral("dns/") + key + dns.join(',')))
            out.append({QStringLiteral("router_dns_changed"), QStringLiteral("medium"), key,
                        QStringLiteral("The IPv6 router %1 now names %2 as DNS, instead of %3.")
                            .arg(who, dns.join(QStringLiteral(", ")), r.dns.join(QStringLiteral(", ")))});
        r.dns = dns;
    }
    if (r.mac.isEmpty()) r.mac = ra.mac;
    return out;
}

}  // namespace shadow
