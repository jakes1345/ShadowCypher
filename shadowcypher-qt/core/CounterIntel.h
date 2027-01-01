#pragma once
#include <QByteArray>
#include <QJsonArray>
#include <QString>
#include <QStringList>

namespace shadow {

// The parts of the desktop Counter-Intel checks that only read text, kept
// here so they can be tested. A check that cannot tell says "unknown" and
// why; it never says "ok" without having looked.

// True for an address a DNS query to which stays on this machine or the local
// network: loopback, RFC 1918 (10/8, 172.16/12, 192.168/16), link-local, and
// IPv6 unique-local (fc00::/7). An interface suffix ("%eth0") is ignored.
// Anything that does not parse counts as not local.
bool isLocalResolver(const QString& address);

// The nameserver lines of a resolv.conf.
QStringList parseResolvConf(const QByteArray& text);

// True when DNS can't leave this machine unencrypted by itself: there is at least
// one server and every one is a loopback resolver of our own (Tor's DNSPort,
// dnscrypt-proxy). systemd-resolved's stub (127.0.0.53/54) doesn't count: it
// forwards to the network's servers.
bool resolverIsLocalOnly(const QStringList& servers);

// The servers `resolvectl dns` prints, from every line ("Global: 1.1.1.1",
// "Link 2 (eth0): 192.168.1.1 fe80::1%2"). A "#name" suffix (DNS over TLS)
// is dropped.
QStringList parseResolvectlDns(const QByteArray& text);

// True when every server is the systemd-resolved stub (127.0.0.53/54), so the
// real upstream servers have to be asked for elsewhere.
bool onlyResolvedStub(const QStringList& servers);

// ARP spoofing as this machine's neighbour table shows it. A device that
// takes over the router's address answers ARP with its own MAC, so the
// table ends up with the router's IP and the device's own IP on one MAC.
// neighbors: rows from NativeTools::parseNeighbors ({ip, mac, interface}).
// Only IPv4 rows count: IPv6 addresses of the router share its MAC by design.
struct NeighVerdict {
    enum Kind { Unknown, Clean, Suspicious } kind = Unknown;
    QString gatewayMac;        // when the router is in the table
    QStringList sharedWith;    // other IPv4 addresses on the router's MAC
};
NeighVerdict judgeNeighbours(const QJsonArray& neighbors, const QString& gatewayIp);

// HTTPS interception: what www.google.com presented. Google signs its own
// certificates (Google Trust Services); a proxy, antivirus or attacker that
// decrypts HTTPS has to present a certificate of its own instead.
struct TlsObservation {
    bool    connected = false;  // a TLS handshake took place
    bool    verified  = false;  // the chain checked out against the system's CAs
    QString issuerOrg;          // organisation of the certificate's issuer
    QString error;              // why it did not connect, or the verification errors
};
struct CheckVerdict { QString status; QString detail; };
CheckVerdict judgeTlsInterception(const TlsObservation& o, const QString& host);

}  // namespace shadow
