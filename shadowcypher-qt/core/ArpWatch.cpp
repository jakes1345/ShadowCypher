#include "ArpWatch.h"
#include <algorithm>

namespace shadow {
namespace {

constexpr quint16 kEtherArp  = 0x0806;
constexpr quint16 kEtherVlan = 0x8100;
const QByteArray  kBroadcast(6, '\xff');

quint16 be16(const QByteArray& b, int at) {
    return quint16((quint8(b[at]) << 8) | quint8(b[at + 1]));
}
quint32 be32(const QByteArray& b, int at) {
    return (quint32(be16(b, at)) << 16) | be16(b, at + 2);
}
void put16(QByteArray& b, quint16 v) { b.append(char(v >> 8)); b.append(char(v & 0xff)); }
void put32(QByteArray& b, quint32 v) { put16(b, quint16(v >> 16)); put16(b, quint16(v & 0xffff)); }

// A MAC a real device could have: not all zeros, not broadcast or multicast.
bool usableMac(const QByteArray& mac) {
    return mac.size() == 6 && mac != QByteArray(6, '\0') && !(quint8(mac[0]) & 0x01);
}

QByteArray arpFrame(const QByteArray& dst, const QByteArray& src, quint16 op, const QByteArray& sha, quint32 spa,
                    const QByteArray& tha, quint32 tpa) {
    QByteArray f;
    f.reserve(60);
    f += dst;
    f += src;
    put16(f, kEtherArp);
    put16(f, 1);        // Ethernet
    put16(f, 0x0800);   // IPv4
    f.append(char(6));
    f.append(char(4));
    put16(f, op);
    f += sha;
    put32(f, spa);
    f += tha;
    put32(f, tpa);
    f.append(QByteArray(60 - f.size(), '\0'));   // minimum Ethernet frame, before the checksum
    return f;
}

}  // namespace

QString ipText(quint32 ip) { return QHostAddress(ip).toString(); }

QString macText(const QByteArray& mac) {
    return QString::fromLatin1(mac.toHex(':'));
}

QByteArray macFromText(const QString& text) {
    const QByteArray hex = text.trimmed().toLatin1().replace(':', "").replace('-', "");
    const QByteArray raw = QByteArray::fromHex(hex);
    return raw.size() == 6 && hex.size() == 12 ? raw : QByteArray();
}

std::optional<ArpPacket> parseArpFrame(const QByteArray& frame) {
    int at = 12;
    if (frame.size() < 14) return std::nullopt;
    quint16 type = be16(frame, at);
    if (type == kEtherVlan) {
        if (frame.size() < 18) return std::nullopt;
        at += 4;
        type = be16(frame, at);
    }
    if (type != kEtherArp) return std::nullopt;
    at += 2;
    if (frame.size() < at + 28) return std::nullopt;
    if (be16(frame, at) != 1 || be16(frame, at + 2) != 0x0800 || quint8(frame[at + 4]) != 6 ||
        quint8(frame[at + 5]) != 4)
        return std::nullopt;
    ArpPacket p;
    p.op          = be16(frame, at + 6);
    p.frameSource = frame.mid(6, 6);
    p.senderMac   = frame.mid(at + 8, 6);
    p.senderIp    = be32(frame, at + 14);
    p.targetMac   = frame.mid(at + 18, 6);
    p.targetIp    = be32(frame, at + 24);
    if (p.op != ArpPacket::Request && p.op != ArpPacket::Reply) return std::nullopt;
    return p;
}

QByteArray buildArpRequest(const QByteArray& ourMac, quint32 ourIp, quint32 targetIp) {
    return arpFrame(kBroadcast, ourMac, ArpPacket::Request, ourMac, ourIp, QByteArray(6, '\0'), targetIp);
}

QByteArray buildArpAnnouncement(const QByteArray& frameSource, const QByteArray& mac, quint32 ip,
                                 const QByteArray& destMac, quint32 destIp) {
    // A gratuitous reply: sender and target are both ip at mac, the message a
    // device sends when its own address changes. Hosts update an entry they
    // already have from it. Linux lets this form, and only this form, replace
    // an entry changed less than a second ago (arp_is_garp in net/ipv4/arp.c
    // asks for the target to repeat the sender); any other reply in that
    // second is ignored, which would hand the race to whoever spoke first.
    Q_UNUSED(destIp);
    const QByteArray to = destMac.size() == 6 ? destMac : kBroadcast;
    return arpFrame(to, frameSource, ArpPacket::Reply, mac, ip, mac, ip);
}

ArpWatch::ArpWatch(quint32 ownIp, QByteArray ownMac, quint32 gateway, qint64 startedMs)
    : m_ownIp(ownIp), m_ownMac(std::move(ownMac)), m_gateway(gateway), m_started(startedMs) {}

void ArpWatch::restore(const QList<Device>& known) {
    for (const Device& d : known) {
        if (d.ip == 0 || !usableMac(d.mac)) continue;
        m_devices.insert(d.ip, d);
        m_known.insert(d.mac, d.lastSeen);
        if (d.ip == m_gateway && m_gatewayMac.isEmpty()) m_gatewayMac = d.mac;
    }
    m_restored = !m_devices.isEmpty();
}

QByteArray ArpWatch::gatewayMac() const { return m_gatewayMac; }

QByteArray ArpWatch::gatewayImpostor(qint64 now) const {
    if (m_gatewayMac.isEmpty()) return {};
    const auto it = m_claims.constFind(m_gateway);
    if (it == m_claims.constEnd()) return {};
    const auto router = std::find_if(it->cbegin(), it->cend(), [this](const Claim& c) { return c.mac == m_gatewayMac; });
    if (router == it->cend() || now - router->lastMs > kLiveMs) return {};
    for (const Claim& c : *it)
        if (c.mac != m_gatewayMac && now - c.lastMs <= 60 * 1000 && router->lastMs > c.firstMs) return c.mac;
    return {};
}

bool ArpWatch::shouldReport(const QString& key, qint64 nowMs, qint64 interval) {
    const auto it = m_reported.constFind(key);
    if (it != m_reported.constEnd() && nowMs - it.value() < interval) return false;
    m_reported.insert(key, nowMs);
    return true;
}

QList<ArpWatch::Finding> ArpWatch::observe(const ArpPacket& p, qint64 now) {
    QList<Finding> out;
    if (p.senderIp == 0 || !usableMac(p.senderMac)) return out;   // probes for a free address claim nothing
    const QByteArray mac = p.senderMac;
    const quint32 ip = p.senderIp;
    if (mac == m_ownMac) return out;

    if (ip == m_ownIp) {
        if (shouldReport(QStringLiteral("own/") + macText(mac), now))
            out.append({QStringLiteral("address_conflict"), QStringLiteral("high"), ipText(ip),
                        QStringLiteral("Another device (%1) claims this box's own address %2. Traffic meant for "
                                       "ShadowCypher may be going to it.").arg(macText(mac), ipText(ip)),
                        {}, ip});
        return out;
    }

    // Who has claimed this address lately, and when each first and last did.
    QList<Claim>& claims = m_claims[ip];
    claims.erase(std::remove_if(claims.begin(), claims.end(),
                                [now](const Claim& c) { return now - c.lastMs > 3 * kLiveMs; }),
                 claims.end());
    auto mine = std::find_if(claims.begin(), claims.end(), [&mac](const Claim& c) { return c.mac == mac; });
    if (mine == claims.end()) {
        claims.append(Claim{mac, now, now});
        mine = claims.end() - 1;
    } else {
        mine->lastMs = now;
    }
    const Claim me = *mine;

    // One device claiming many addresses in a short time.
    QHash<quint32, qint64>& ips = m_byMac[mac];
    ips.insert(ip, now);
    for (auto it = ips.begin(); it != ips.end();)
        it = now - it.value() > kHoardMs ? ips.erase(it) : std::next(it);
    if (ips.size() >= kHoardCount && mac != m_gatewayMac &&
        shouldReport(QStringLiteral("hoard/") + macText(mac), now, kDayMs)) {
        QStringList list;
        for (auto it = ips.cbegin(); it != ips.cend(); ++it) list.append(ipText(it.key()));
        list.sort();
        out.append({QStringLiteral("address_hoarding"), QStringLiteral("medium"), macText(mac),
                    QStringLiteral("One device (%1) claimed %2 addresses within a minute: %3. Ordinary devices "
                                   "have one. ARP spoofing tools claim many; so does a Wi-Fi range extender answering for the "
                                   "devices behind it. If %1 is not your extender, find out what it is.")
                        .arg(macText(mac)).arg(ips.size()).arg(list.join(QStringLiteral(", "))),
                    {}, ip});
    }

    if (ip == m_gateway) {
        if (m_gatewayMac.isEmpty()) m_gatewayMac = mac;
        if (mac != m_gatewayMac) {
            const auto router = std::find_if(claims.cbegin(), claims.cend(),
                                             [this](const Claim& c) { return c.mac == m_gatewayMac; });
            const bool routerSpokeSince = router != claims.cend() && router->lastMs > me.firstMs;
            if (routerSpokeSince) {
                // Both are answering for the router: one of them is lying, and
                // it is not the one that has been the router all along.
                if (shouldReport(QStringLiteral("router/") + macText(mac), now))
                    out.append({QStringLiteral("router_impersonated"), QStringLiteral("high"), ipText(ip),
                                QStringLiteral("A device (%1) is answering for the router %2, whose own address is "
                                               "%3. Internet traffic from devices that believe it goes through that "
                                               "device first, where it can be read or changed: ARP spoofing.")
                                    .arg(macText(mac), ipText(ip), macText(m_gatewayMac)),
                                m_gatewayMac, ip});
            } else if (router == claims.cend() || now - router->lastMs > kLiveMs) {
                // The router went quiet and something else has its address.
                out.append({QStringLiteral("router_changed"), QStringLiteral("medium"), ipText(ip),
                            QStringLiteral("The router %1 is now a different device: %2 instead of %3. If you did "
                                           "not replace or reset the router, find out what %2 is.")
                                .arg(ipText(ip), macText(mac), macText(m_gatewayMac)),
                            {}, ip});
                m_gatewayMac = mac;
            }
            // Otherwise: wait. Whether the router speaks again decides which it is.
        }
    } else {
        for (const Claim& other : std::as_const(claims)) {
            if (other.mac == mac) continue;
            const bool interleaved = other.lastMs > me.firstMs && now - other.lastMs <= kConflictMs;
            if (interleaved && shouldReport(QStringLiteral("conflict/") + ipText(ip), now)) {
                out.append({QStringLiteral("address_conflict"), QStringLiteral("medium"), ipText(ip),
                            QStringLiteral("Two devices keep claiming %1: %2 and %3. Either two devices were given the "
                                           "same address, or one is pretending to be the other. A device moving between the "
                                               "router and a range extender can look like this too.")
                                .arg(ipText(ip), macText(other.mac), macText(mac)),
                            {}, ip});
            }
        }
    }

    // The binding believed: for the router, its own MAC, not an impostor's.
    Device& d = m_devices[ip];
    if (d.ip == 0) {
        d.ip = ip;
        d.firstSeen = now;
    }
    if (ip != m_gateway || mac == m_gatewayMac) d.mac = mac;
    d.lastSeen = now;

    // A device first heard claiming the router's address is reported for that,
    // not as a new device with the router's address; it is new when it claims its own.
    const bool claimingRouter = ip == m_gateway && mac != m_gatewayMac;
    if (!claimingRouter && !m_known.contains(mac)) {
        m_known.insert(mac, now);
        if (baselined(now) && shouldReport(QStringLiteral("new/") + macText(mac), now))
            out.append({QStringLiteral("new_device"), QStringLiteral("low"), ipText(ip),
                        QStringLiteral("New device on the network: %1 (%2).").arg(ipText(ip), macText(mac)), {}, ip});
    }
    return out;
}

QList<ArpWatch::Device> ArpWatch::devices() const {
    QList<Device> out = m_devices.values();
    std::sort(out.begin(), out.end(), [](const Device& a, const Device& b) { return a.ip < b.ip; });
    return out;
}

}  // namespace shadow
