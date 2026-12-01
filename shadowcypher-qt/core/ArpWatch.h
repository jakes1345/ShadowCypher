#pragma once
#include <QByteArray>
#include <QHash>
#include <QHostAddress>
#include <QJsonArray>
#include <QList>
#include <QString>
#include <optional>

namespace shadow {

// One ARP message as it went past on the wire.
struct ArpPacket {
    enum Op : quint16 { Request = 1, Reply = 2 };
    quint16    op = 0;
    QByteArray frameSource;   // Ethernet source address, 6 bytes
    QByteArray senderMac;     // what the sender says its address is
    quint32    senderIp = 0;
    QByteArray targetMac;
    quint32    targetIp = 0;
};

// An Ethernet frame holding IPv4-over-Ethernet ARP, or nothing.
std::optional<ArpPacket> parseArpFrame(const QByteArray& frame);

// "Who has target? Tell sender": a broadcast request, as an Ethernet frame.
QByteArray buildArpRequest(const QByteArray& ourMac, quint32 ourIp, quint32 targetIp);

// "ip is at mac", sent from this box (frameSource) to dest: what the box
// sends to put right a binding someone is lying about. The frame comes from
// this box's own address, so switches keep sending the router's traffic to
// the router; only the ARP part names the router.
QByteArray buildArpAnnouncement(const QByteArray& frameSource, const QByteArray& mac, quint32 ip,
                                 const QByteArray& destMac = {}, quint32 destIp = 0);

QString macText(const QByteArray& mac);          // "aa:bb:cc:dd:ee:ff"
QByteArray macFromText(const QString& text);     // 6 bytes, or empty

// Watches who says which address is theirs. The kernel trusts the last ARP
// message it hears, so whoever answers "the router is at my address" gets the
// traffic meant for the router: that is ARP spoofing, and it is how a device
// on the network reads or changes what other devices send.
//
// What it can see: every broadcast on the network (all ARP requests, and the
// announcements spoofing tools send to everyone), replies to this box's own
// sweeps, and whatever is sent to this box. On a switch it does not see a
// lie told to one other device only, unless that liar also answers the
// sweep; most tools do, because they claim the address to everyone.
//
// What it raises:
//  - router_impersonated (high): a second device answers for the router's
//    address while the router itself is still answering. Traffic for the
//    internet is being pulled through that device.
//  - router_changed (medium): the router's address moved to a new device and
//    the old one went quiet: a new router, or a takeover; the owner decides.
//  - address_conflict (medium): two devices keep claiming the same address;
//    high when one of them claims this box's own address.
//  - address_hoarding (medium, once a day per device): one device claims many
//    addresses at once, which spoofing tools do. So does a Wi-Fi range
//    extender that answers for the devices behind it, which the text says.
//  - new_device (low): a device not seen before, once the first look at the
//    network is over.
class ArpWatch {
public:
    struct Finding {
        QString type;
        QString severity;     // "low" | "medium" | "high"
        QString subject;      // the address it is about
        QString description;
        QByteArray trueMac;   // router_impersonated: the router's own address, for repair
        quint32 ip = 0;
    };
    struct Device {
        quint32    ip = 0;
        QByteArray mac;
        qint64     firstSeen = 0;   // ms
        qint64     lastSeen = 0;
    };

    // Seconds.
    static constexpr qint64 kBaselineMs    = 10 * 60 * 1000;  // first look: learn, do not report
    static constexpr qint64 kLiveMs        = 3 * 60 * 1000;   // still answering within this
    static constexpr qint64 kConflictMs    = 2 * 60 * 1000;
    static constexpr int    kHoardCount    = 4;
    static constexpr qint64 kHoardMs       = 60 * 1000;
    static constexpr qint64 kRepeatMs      = 30 * 60 * 1000;  // the same finding again after this
    static constexpr qint64 kDayMs         = 24 * 60 * 60 * 1000;

    // ownIp/ownMac: this box, never reported. gateway: the router's IP.
    ArpWatch(quint32 ownIp, QByteArray ownMac, quint32 gateway, qint64 startedMs);

    // Restores devices remembered from an earlier run; with any, the first
    // look is over and new devices are reported at once.
    void restore(const QList<Device>& known);
    void setGateway(quint32 gateway) { m_gateway = gateway; }
    quint32 gateway() const { return m_gateway; }

    // The router's MAC as learned, once known.
    QByteArray gatewayMac() const;

    QList<Finding> observe(const ArpPacket& p, qint64 nowMs);

    // While someone is answering for the router and the router is answering
    // too: the impostor's MAC. Empty otherwise, including when the router has
    // gone quiet, so the box never re-announces a router that is not there.
    QByteArray gatewayImpostor(qint64 nowMs) const;

    QList<Device> devices() const;
    bool baselined(qint64 nowMs) const { return m_restored || nowMs - m_started >= kBaselineMs; }

private:
    struct Claim { QByteArray mac; qint64 firstMs; qint64 lastMs; };
    bool  shouldReport(const QString& key, qint64 nowMs, qint64 interval = kRepeatMs);

    quint32    m_ownIp;
    QByteArray m_ownMac;
    quint32    m_gateway;
    qint64     m_started;
    bool       m_restored = false;
    QByteArray m_gatewayMac;      // the router's MAC as first learned and still trusted

    QHash<quint32, Device>            m_devices;     // by IP: the binding currently believed
    QHash<quint32, QList<Claim>>      m_claims;      // every MAC heard for each IP lately
    QHash<QByteArray, QHash<quint32, qint64>> m_byMac; // IPs each MAC claimed, and when
    QHash<QString, qint64>            m_reported;
    QHash<QByteArray, qint64>         m_known;       // MACs ever seen, for new_device
};

QString ipText(quint32 ip);

}  // namespace shadow
