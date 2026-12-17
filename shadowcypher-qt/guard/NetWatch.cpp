#include "NetWatch.h"
#include "LanInfo.h"
#include <QDateTime>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkDatagram>
#include <QNetworkInterface>
#include <QRandomGenerator>
#include <QSaveFile>
#include <QSocketNotifier>
#include <QUdpSocket>

#include <arpa/inet.h>
#include <cerrno>
#include <cstring>
#include <linux/if_ether.h>
#include <linux/if_packet.h>
#include <net/if.h>
#include <netinet/icmp6.h>
#include <sys/socket.h>
#include <unistd.h>

using shadow::ArpWatch;
using shadow::ipText;
using shadow::macText;

namespace {
constexpr int kMaxSweepHosts = 1024;
QString iso(qint64 ms) { return QDateTime::fromMSecsSinceEpoch(ms).toUTC().toString(Qt::ISODate); }
qint64 fromIso(const QString& s) { return QDateTime::fromString(s, Qt::ISODate).toMSecsSinceEpoch(); }
}  // namespace

NetWatch::NetWatch(Settings settings, QString statePath, shadow::IncidentLog* incidents, QObject* parent)
    : QObject(parent), m_settings(std::move(settings)), m_statePath(std::move(statePath)), m_incidents(incidents) {}

NetWatch::~NetWatch() {
    if (m_arp) saveState();
    if (m_arpFd >= 0) ::close(m_arpFd);
    if (m_raFd >= 0) ::close(m_raFd);
}

qint64 NetWatch::now() const { return QDateTime::currentMSecsSinceEpoch(); }

bool NetWatch::start() {
    const shadow::DefaultRoute route = shadow::defaultRoute();
    m_iface = m_settings.interface.isEmpty() ? route.interface : m_settings.interface;
    if (m_iface.isEmpty()) {
        m_error = QStringLiteral("no network interface with a default route");
        return false;
    }
    if (!route.gateway.isNull() && route.interface == m_iface) m_gateway = route.gateway.toIPv4Address();

    const QNetworkInterface nif = QNetworkInterface::interfaceFromName(m_iface);
    if (!nif.isValid()) {
        m_error = QStringLiteral("no interface ") + m_iface;
        return false;
    }
    m_ifindex = nif.index();
    m_mac = shadow::macFromText(nif.hardwareAddress());
    for (const QNetworkAddressEntry& e : nif.addressEntries()) {
        if (e.ip().protocol() != QAbstractSocket::IPv4Protocol) continue;
        m_ip = e.ip().toIPv4Address();
        m_netmask = e.netmask().toIPv4Address();
        break;
    }
    if (m_mac.isEmpty() || m_ip == 0) {
        m_error = m_iface + QStringLiteral(" has no IPv4 address yet");
        return false;
    }

    const qint64 t = now();
    m_arp = std::make_unique<ArpWatch>(m_ip, m_mac, m_gateway, t);
    m_ra  = std::make_unique<shadow::RaWatch>(t, m_mac);
    loadState();

    QStringList problems;

    // ARP: every ARP frame on the interface, both ways.
    m_arpFd = ::socket(AF_PACKET, SOCK_RAW | SOCK_NONBLOCK | SOCK_CLOEXEC, htons(ETH_P_ARP));
    if (m_arpFd >= 0) {
        sockaddr_ll sll{};
        sll.sll_family   = AF_PACKET;
        sll.sll_protocol = htons(ETH_P_ARP);
        sll.sll_ifindex  = m_ifindex;
        if (::bind(m_arpFd, reinterpret_cast<sockaddr*>(&sll), sizeof sll) != 0) {
            problems << QStringLiteral("ARP: ") + QString::fromLocal8Bit(std::strerror(errno));
            ::close(m_arpFd);
            m_arpFd = -1;
        }
    } else {
        problems << QStringLiteral("ARP: ") + QString::fromLocal8Bit(std::strerror(errno)) +
                        QStringLiteral(" (needs CAP_NET_RAW)");
    }
    if (m_arpFd >= 0) {
        m_arpNotifier = new QSocketNotifier(m_arpFd, QSocketNotifier::Read, this);
        connect(m_arpNotifier, &QSocketNotifier::activated, this, &NetWatch::readArp);

        connect(&m_sweepTimer, &QTimer::timeout, this, &NetWatch::sweep);
        m_sweepTimer.start(m_settings.sweepMinutes * 60 * 1000);
        QTimer::singleShot(20000, this, &NetWatch::sweep);
        m_sweepStepTimer.setInterval(10);   // 100 questions a second at most
        connect(&m_sweepStepTimer, &QTimer::timeout, this, &NetWatch::sweepStep);
        connect(&m_routerTimer, &QTimer::timeout, this, &NetWatch::askRouter);
        m_routerTimer.start(30000);
        askRouter();
        connect(&m_repairTimer, &QTimer::timeout, this, &NetWatch::repairTick);
        m_repairTimer.start(1000);
    }

    // IPv6 router advertisements.
    m_raFd = ::socket(AF_INET6, SOCK_RAW | SOCK_NONBLOCK | SOCK_CLOEXEC, IPPROTO_ICMPV6);
    if (m_raFd >= 0) {
        icmp6_filter filter;
        ICMP6_FILTER_SETBLOCKALL(&filter);
        ICMP6_FILTER_SETPASS(ND_ROUTER_ADVERT, &filter);
        const QByteArray name = m_iface.toLocal8Bit();
        if (::setsockopt(m_raFd, IPPROTO_ICMPV6, ICMP6_FILTER, &filter, sizeof filter) != 0 ||
            ::setsockopt(m_raFd, SOL_SOCKET, SO_BINDTODEVICE, name.constData(), socklen_t(name.size())) != 0) {
            problems << QStringLiteral("IPv6: ") + QString::fromLocal8Bit(std::strerror(errno));
            ::close(m_raFd);
            m_raFd = -1;
        } else {
            m_raNotifier = new QSocketNotifier(m_raFd, QSocketNotifier::Read, this);
            connect(m_raNotifier, &QSocketNotifier::activated, this, &NetWatch::readRa);
        }
    } else {
        problems << QStringLiteral("IPv6: ") + QString::fromLocal8Bit(std::strerror(errno));
    }

    // DHCP: asked every half hour. Port 68 is also the box's own DHCP
    // client's, so it is held only for the few seconds of each check.
    m_dhcpMac = QByteArray(6, '\0');
    for (char& c : m_dhcpMac) c = char(QRandomGenerator::system()->bounded(256));
    m_dhcpMac[0] = char((quint8(m_dhcpMac[0]) & 0xfc) | 0x02);   // locally administered, not multicast
    connect(&m_dhcpTimer, &QTimer::timeout, this, &NetWatch::dhcpProbe);
    m_dhcpTimer.start(m_settings.dhcpMinutes * 60 * 1000);
    QTimer::singleShot(60000, this, &NetWatch::dhcpProbe);

    connect(&m_saveTimer, &QTimer::timeout, this, &NetWatch::saveState);
    m_saveTimer.start(5 * 60 * 1000);

    m_error = problems.join(QStringLiteral("; "));
    qInfo("[watch] %s %s (%s), router %s%s%s", qPrintable(m_iface), qPrintable(ipText(m_ip)),
          qPrintable(macText(m_mac)), m_gateway ? qPrintable(ipText(m_gateway)) : "none",
          m_error.isEmpty() ? "" : "; not watching: ", qPrintable(m_error));
    return true;   // the DHCP check works on its own even without the raw sockets
}

bool NetWatch::sendFrame(const QByteArray& frame) {
    if (m_arpFd < 0 || frame.size() < 14) return false;
    sockaddr_ll to{};
    to.sll_family  = AF_PACKET;
    to.sll_ifindex = m_ifindex;
    to.sll_halen   = 6;
    std::memcpy(to.sll_addr, frame.constData(), 6);
    return ::sendto(m_arpFd, frame.constData(), size_t(frame.size()), 0, reinterpret_cast<sockaddr*>(&to),
                    sizeof to) == frame.size();
}

void NetWatch::readArp() {
    char buf[2048];
    for (;;) {
        sockaddr_ll from{};
        socklen_t len = sizeof from;
        const ssize_t n = ::recvfrom(m_arpFd, buf, sizeof buf, 0, reinterpret_cast<sockaddr*>(&from), &len);
        if (n <= 0) return;
        // What this box sends (sweeps, repairs) is not what the network says.
        if (from.sll_pkttype == PACKET_OUTGOING) continue;
        const auto p = shadow::parseArpFrame(QByteArray(buf, int(n)));
        if (!p) continue;
        const QList<ArpWatch::Finding> found = m_arp->observe(*p, now());
        // Someone else says it is the router: ask the router at once. If it is
        // still there its answer settles that the other one is lying.
        if (p->senderIp == m_gateway && p->senderMac != m_arp->gatewayMac() && now() - m_lastAskMs > 1000) {
            m_lastAskMs = now();
            askRouter();
        }
        // Answer each lie about the router as it is told, rather than up to a
        // second later: devices then hold the lie for moments, not most of the time.
        if (p->senderIp == m_gateway && !p->senderMac.isEmpty() && p->senderMac == m_arp->gatewayImpostor(now()))
            repairTick();
        for (const ArpWatch::Finding& f : found) {
            QString text = f.description;
            if (f.type == QStringLiteral("router_impersonated"))
                text += m_settings.repair
                            ? QStringLiteral(" ShadowCypher is telling every device where the router really is, for "
                                             "as long as this goes on. That undoes the lie on most devices, but the "
                                             "impostor can keep repeating it: find the device and unplug it.")
                            : QStringLiteral(" Pushing back is turned off in the settings.");
            record(f.type, f.severity, f.subject, text);
        }
    }
}

void NetWatch::readRa() {
    char buf[2048];
    for (;;) {
        sockaddr_in6 from{};
        socklen_t len = sizeof from;
        const ssize_t n = ::recvfrom(m_raFd, buf, sizeof buf, 0, reinterpret_cast<sockaddr*>(&from), &len);
        if (n <= 0) return;
        QHostAddress source(reinterpret_cast<sockaddr*>(&from));
        source.setScopeId(QString());
        const auto ra = shadow::parseRouterAdvert(QByteArray(buf, int(n)), source);
        if (!ra) continue;
        for (const shadow::RaWatch::Finding& f : m_ra->observe(*ra, now()))
            record(f.type, f.severity, f.subject, f.description);
    }
}

void NetWatch::sweep() {
    if (m_sweepStepTimer.isActive() || m_netmask == 0) return;
    quint32 first = (m_ip & m_netmask) + 1;
    quint32 last  = (m_ip | ~m_netmask) - 1;
    if (last < first) return;
    if (last - first + 1 > kMaxSweepHosts) {
        // A big network: the 1024 addresses around this box's own.
        first = (m_ip & ~quint32(kMaxSweepHosts - 1)) + 1;
        last  = first + kMaxSweepHosts - 3;
    }
    m_sweepNext = first;
    m_sweepEnd  = last;
    m_lastSweepMs = now();
    m_sweepStepTimer.start();
}

void NetWatch::sweepStep() {
    if (m_sweepNext > m_sweepEnd) {
        m_sweepStepTimer.stop();
        return;
    }
    const quint32 target = m_sweepNext++;
    if (target != m_ip) sendFrame(shadow::buildArpRequest(m_mac, m_ip, target));
}

void NetWatch::askRouter() {
    if (m_gateway) sendFrame(shadow::buildArpRequest(m_mac, m_ip, m_gateway));
}

void NetWatch::repairTick() {
    // At most ten rounds a second, however fast the impostor goes.
    const qint64 t = now();
    if (t - m_lastRepairMs < 90) return;
    const QByteArray impostor = m_arp ? m_arp->gatewayImpostor(now()) : QByteArray();
    const bool active = m_settings.repair && !impostor.isEmpty();
    if (active != m_repairing) {
        m_repairing = active;
        // Devices ignore a change to an entry for about a second after the last
        // one (Linux: locktime), so whoever speaks first after that wins. Ten
        // corrections a second win that race against tools that lie once or
        // twice a second; when nothing is happening, look once a second.
        m_repairTimer.setInterval(active ? 100 : 1000);
        qInfo("[watch] %s", active ? qPrintable(QStringLiteral("router impersonated by ") + macText(impostor) +
                                                QStringLiteral(": announcing the real router"))
                                   : "router impersonation has stopped");
    }
    if (!active) return;
    m_lastRepairMs = t;
    const QByteArray router = m_arp->gatewayMac();
    sendFrame(shadow::buildArpAnnouncement(m_mac, router, m_gateway));
    for (const ArpWatch::Device& d : m_arp->devices()) {
        if (d.ip == m_gateway || d.mac == impostor || d.mac == router) continue;
        if (now() - d.lastSeen > 30 * 60 * 1000) continue;
        sendFrame(shadow::buildArpAnnouncement(m_mac, router, m_gateway, d.mac, d.ip));
    }
    ++m_repairsSent;
}

void NetWatch::dhcpProbe() {
    if (m_dhcp) return;   // one at a time
    m_dhcp = new QUdpSocket(this);
    if (!m_dhcp->bind(QHostAddress::AnyIPv4, 68, QUdpSocket::ShareAddress | QUdpSocket::ReuseAddressHint)) {
        m_dhcpError = m_dhcp->errorString();
        qWarning("[watch] DHCP check skipped: %s", qPrintable(m_dhcpError));
        m_dhcp->deleteLater();
        m_dhcp = nullptr;
        return;
    }
    m_dhcpError.clear();
    m_offers.clear();
    m_dhcpXid = QRandomGenerator::system()->generate();
    connect(m_dhcp, &QUdpSocket::readyRead, this, [this]() {
        while (m_dhcp && m_dhcp->hasPendingDatagrams()) {
            const QNetworkDatagram d = m_dhcp->receiveDatagram();
            if (const auto o = shadow::parseDhcpOffer(d.data(), m_dhcpXid, d.senderAddress().toIPv4Address()))
                m_offers.append(*o);
        }
    });
    m_dhcp->writeDatagram(shadow::buildDhcpDiscover(m_dhcpXid, m_dhcpMac), QHostAddress::Broadcast, 67);
    QTimer::singleShot(6000, this, [this]() {
        m_dhcp->close();
        m_dhcp->deleteLater();
        m_dhcp = nullptr;
        m_lastDhcpMs = now();
        m_lastOffers = QJsonArray();
        for (const shadow::DhcpOffer& o : std::as_const(m_offers)) {
            QJsonArray dns;
            for (quint32 a : o.dns) dns.append(ipText(a));
            m_lastOffers.append(QJsonObject{{QStringLiteral("server"), ipText(o.server)},
                                            {QStringLiteral("router"), o.router ? ipText(o.router) : QString()},
                                            {QStringLiteral("dns"), dns}});
        }
        for (const shadow::DhcpFinding& f : shadow::judgeDhcpOffers(m_offers, m_gateway, m_settings.dhcpServer))
            record(f.type, f.severity, f.subject, f.description);
        m_dhcpXid = 0;
    });
}

void NetWatch::record(const QString& type, const QString& severity, const QString& subject,
                      const QString& description) {
    bool isNew = false;
    const QJsonObject o = m_incidents->add(type, severity, subject, description, now(), &isNew);
    if (isNew) qInfo("[watch] %s: %s", qPrintable(type), qPrintable(description));
    emit incident(o, isNew);
}

void NetWatch::loadState() {
    QFile f(m_statePath);
    if (!f.open(QIODevice::ReadOnly)) return;
    const QJsonObject root = QJsonDocument::fromJson(f.readAll()).object();
    // A box moved to another network starts its first look again.
    if (root.value(QStringLiteral("gateway")).toString() != ipText(m_gateway)) return;
    QList<ArpWatch::Device> devices;
    for (const QJsonValue& v : root.value(QStringLiteral("devices")).toArray()) {
        const QJsonObject o = v.toObject();
        devices.append({QHostAddress(o.value(QStringLiteral("ip")).toString()).toIPv4Address(),
                        shadow::macFromText(o.value(QStringLiteral("mac")).toString()),
                        fromIso(o.value(QStringLiteral("first_seen")).toString()),
                        fromIso(o.value(QStringLiteral("last_seen")).toString())});
    }
    m_arp->restore(devices);
    QList<shadow::RaWatch::Router> routers;
    for (const QJsonValue& v : root.value(QStringLiteral("ipv6_routers")).toArray()) {
        const QJsonObject o = v.toObject();
        QStringList dns;
        for (const QJsonValue& d : o.value(QStringLiteral("dns")).toArray()) dns.append(d.toString());
        routers.append({QHostAddress(o.value(QStringLiteral("address")).toString()),
                        shadow::macFromText(o.value(QStringLiteral("mac")).toString()), dns,
                        fromIso(o.value(QStringLiteral("last_seen")).toString())});
    }
    m_ra->restore(routers);
}

void NetWatch::saveState() {
    if (!m_arp) return;
    QJsonArray routers;
    for (const shadow::RaWatch::Router& r : m_ra->routers())
        routers.append(QJsonObject{{QStringLiteral("address"), r.source.toString()},
                                   {QStringLiteral("mac"), macText(r.mac)},
                                   {QStringLiteral("dns"), QJsonArray::fromStringList(r.dns)},
                                   {QStringLiteral("last_seen"), iso(r.lastSeen)}});
    const QJsonObject root{{QStringLiteral("gateway"), ipText(m_gateway)},
                           {QStringLiteral("devices"), devices()},
                           {QStringLiteral("ipv6_routers"), routers}};
    QSaveFile f(m_statePath);
    if (f.open(QIODevice::WriteOnly)) {
        f.write(QJsonDocument(root).toJson(QJsonDocument::Compact));
        f.commit();
    }
}

QJsonArray NetWatch::devices() const {
    QJsonArray out;
    if (!m_arp) return out;
    for (const ArpWatch::Device& d : m_arp->devices()) {
        QJsonObject o{{QStringLiteral("ip"), ipText(d.ip)},
                      {QStringLiteral("mac"), macText(d.mac)},
                      {QStringLiteral("first_seen"), iso(d.firstSeen)},
                      {QStringLiteral("last_seen"), iso(d.lastSeen)}};
        if (d.ip == m_gateway) o[QStringLiteral("router")] = true;
        out.append(o);
    }
    return out;
}

QJsonObject NetWatch::status() const {
    QJsonObject o{{QStringLiteral("interface"), m_iface},
                  {QStringLiteral("address"), m_ip ? ipText(m_ip) : QString()},
                  {QStringLiteral("router"), m_gateway ? ipText(m_gateway) : QString()},
                  {QStringLiteral("router_mac"), m_arp ? macText(m_arp->gatewayMac()) : QString()},
                  {QStringLiteral("arp_watch"), m_arpFd >= 0},
                  {QStringLiteral("ipv6_watch"), m_raFd >= 0},
                  {QStringLiteral("dhcp_probe"), m_dhcpError.isEmpty()},
                  {QStringLiteral("repair"), m_settings.repair},
                  {QStringLiteral("repairing"), m_repairing},
                  {QStringLiteral("repairs_sent"), m_repairsSent},
                  {QStringLiteral("learning"), m_arp ? !m_arp->baselined(now()) : false}};
    if (m_lastSweepMs) o[QStringLiteral("last_sweep")] = iso(m_lastSweepMs);
    if (m_lastDhcpMs) {
        o[QStringLiteral("last_dhcp_probe")] = iso(m_lastDhcpMs);
        o[QStringLiteral("dhcp_offers")] = m_lastOffers;
    }
    if (!m_error.isEmpty()) o[QStringLiteral("problems")] = m_error;
    return o;
}
