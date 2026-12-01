#include "DhcpProbe.h"
#include "ArpWatch.h"
#include <QSet>

namespace shadow {
namespace {

constexpr quint32 kMagic = 0x63825363;
constexpr int     kFixed = 236;   // the fixed part, before the magic cookie

void put16(QByteArray& b, quint16 v) { b.append(char(v >> 8)); b.append(char(v & 0xff)); }
void put32(QByteArray& b, quint32 v) { put16(b, quint16(v >> 16)); put16(b, quint16(v & 0xffff)); }
quint32 be32(const QByteArray& b, int at) {
    return (quint32(quint8(b[at])) << 24) | (quint32(quint8(b[at + 1])) << 16) |
           (quint32(quint8(b[at + 2])) << 8) | quint32(quint8(b[at + 3]));
}

}  // namespace

QByteArray buildDhcpDiscover(quint32 xid, const QByteArray& chaddr) {
    QByteArray p;
    p.reserve(300);
    p.append(char(1));        // BOOTREQUEST
    p.append(char(1));        // Ethernet
    p.append(char(6));
    p.append(char(0));        // hops
    put32(p, xid);
    put16(p, 0);              // secs
    put16(p, 0x8000);         // broadcast the reply
    p.append(QByteArray(16, '\0'));   // ciaddr, yiaddr, siaddr, giaddr
    p += chaddr.left(6);
    p.append(QByteArray(10 + 64 + 128, '\0'));
    put32(p, kMagic);
    p.append(char(53)); p.append(char(1)); p.append(char(1));                    // DHCPDISCOVER
    p.append(char(55)); p.append(char(3)); p.append(char(1)); p.append(char(3)); p.append(char(6));  // mask, router, DNS
    p.append(char(255));
    if (p.size() < 300) p.append(QByteArray(300 - p.size(), '\0'));  // some servers drop shorter BOOTP packets
    return p;
}

std::optional<DhcpOffer> parseDhcpOffer(const QByteArray& packet, quint32 xid, quint32 fromIp) {
    if (packet.size() < kFixed + 4 || quint8(packet[0]) != 2 || be32(packet, 4) != xid ||
        be32(packet, kFixed) != kMagic)
        return std::nullopt;
    DhcpOffer o;
    o.from    = fromIp;
    o.offered = be32(packet, 16);
    int type = 0;
    int at = kFixed + 4;
    while (at < packet.size()) {
        const quint8 code = quint8(packet[at]);
        if (code == 255) break;
        if (code == 0) { ++at; continue; }
        if (at + 1 >= packet.size()) return std::nullopt;
        const int len = quint8(packet[at + 1]);
        const int data = at + 2;
        if (data + len > packet.size()) return std::nullopt;
        if (code == 53 && len == 1) type = quint8(packet[data]);
        else if (code == 54 && len == 4) o.server = be32(packet, data);
        else if (code == 3 && len >= 4) o.router = be32(packet, data);
        else if (code == 6) for (int i = 0; i + 4 <= len; i += 4) o.dns.append(be32(packet, data + i));
        at = data + len;
    }
    if (type != 2) return std::nullopt;   // DHCPOFFER only
    if (o.server == 0) o.server = fromIp;
    return o;
}

QList<DhcpFinding> judgeDhcpOffers(const QList<DhcpOffer>& offers, quint32 gateway, quint32 expectedServer) {
    QList<DhcpFinding> out;
    if (offers.isEmpty()) return out;
    const quint32 expected = expectedServer ? expectedServer : gateway;
    QSet<quint32> servers;
    for (const DhcpOffer& o : offers) servers.insert(o.server);

    QSet<quint32> handled;
    for (const DhcpOffer& o : offers) {
        if (handled.contains(o.server)) continue;   // one finding per server, however many offers it sent
        handled.insert(o.server);
        if (o.server == expected) {
            // The right server, but check it still sends devices to the right router.
            if (gateway && o.router && o.router != gateway)
                out.append({QStringLiteral("rogue_dhcp"), QStringLiteral("high"), ipText(o.server),
                            QStringLiteral("The DHCP server %1 tells new devices their router is %2, but the router "
                                           "is %3. Devices that join will send their traffic to %2.")
                                .arg(ipText(o.server), ipText(o.router), ipText(gateway))});
            continue;
        }
        QString what = QStringLiteral("%1 is handing out network settings").arg(ipText(o.server));
        if (o.router) what += QStringLiteral(", naming %1 as the router").arg(ipText(o.router));
        if (!o.dns.isEmpty()) {
            QStringList d;
            for (quint32 a : o.dns) d.append(ipText(a));
            what += QStringLiteral(" and %1 as DNS").arg(d.join(QStringLiteral(", ")));
        }
        const bool takesTraffic = o.router && gateway && o.router != gateway;
        const bool both = servers.contains(expected);
        QString why;
        if (both)
            why = QStringLiteral(" alongside %1. Devices take whichever answers first, so some will get these "
                                 "settings.").arg(ipText(expected));
        else
            why = expectedServer ? QStringLiteral(" instead of %1, the server you confirmed.").arg(ipText(expected))
                                 : QStringLiteral(" instead of the router %1. If you set up %2 as the DHCP server, "
                                                  "confirm it; otherwise find out what it is.")
                                       .arg(ipText(expected), ipText(o.server));
        out.append({QStringLiteral("rogue_dhcp"),
                    (both || takesTraffic) ? QStringLiteral("high") : QStringLiteral("medium"),
                    ipText(o.server), what + why});
    }
    return out;
}

}  // namespace shadow
