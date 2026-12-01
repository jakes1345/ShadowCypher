#pragma once
#include <QByteArray>
#include <QList>
#include <QString>
#include <optional>

namespace shadow {

// Rogue DHCP: a device that hands out network settings it should not. A
// device that joins the network takes the first offer it gets, so a rogue
// server that answers faster than the router can name itself as the router
// or the DNS server for everyone who joins after it. The probe asks the way
// a device joining would (DHCPDISCOVER, RFC 2131) and lists every server that
// answers; on a normal home network that is the router alone.
//
// The probe never takes an address: it only asks, under a made-up hardware
// address of its own, and ignores the offers after reading them.

struct DhcpOffer {
    quint32 server = 0;        // option 54, else the address it came from
    quint32 offered = 0;       // yiaddr
    quint32 router = 0;        // option 3, first entry
    QList<quint32> dns;        // option 6
    quint32 from = 0;          // the IP the offer came from
};

// A DHCPDISCOVER from chaddr (6 bytes) with transaction ID xid, asking for the
// reply to be broadcast (this box has no address from that server to be sent to).
QByteArray buildDhcpDiscover(quint32 xid, const QByteArray& chaddr);

// A DHCPOFFER for xid, or nothing.
std::optional<DhcpOffer> parseDhcpOffer(const QByteArray& packet, quint32 xid, quint32 fromIp);

struct DhcpFinding {
    QString type;          // "rogue_dhcp"
    QString severity;
    QString subject;
    QString description;
};

// What the offers of one probe say. expectedServer: the server the owner
// confirmed, or 0 to expect the router. gateway: the router this box uses.
QList<DhcpFinding> judgeDhcpOffers(const QList<DhcpOffer>& offers, quint32 gateway, quint32 expectedServer);

}  // namespace shadow
