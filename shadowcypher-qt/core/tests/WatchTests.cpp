#include "ArpWatch.h"
#include "DhcpProbe.h"
#include "IncidentLog.h"
#include "LanInfo.h"
#include "RaWatch.h"
#include <QFile>
#include <QTemporaryDir>
#include <QTest>

using namespace shadow;

namespace {

constexpr qint64 kMin = 60 * 1000;

quint32 ip(const char* text) { return QHostAddress(QString::fromLatin1(text)).toIPv4Address(); }
QByteArray mac(const char* text) { return macFromText(QString::fromLatin1(text)); }

const quint32    kOwnIp   = ip("192.168.1.2");
const QByteArray kOwnMac  = mac("02:00:00:00:00:02");
const quint32    kRouter  = ip("192.168.1.1");
const QByteArray kRouterMac = mac("aa:aa:aa:aa:aa:01");
const QByteArray kEvilMac   = mac("ee:ee:ee:ee:ee:66");

ArpPacket claim(quint32 sender, const QByteArray& senderMac, ArpPacket::Op op = ArpPacket::Reply) {
    ArpPacket p;
    p.op = op;
    p.frameSource = senderMac;
    p.senderMac = senderMac;
    p.senderIp = sender;
    p.targetMac = kOwnMac;
    p.targetIp = kOwnIp;
    return p;
}

QStringList types(const QList<ArpWatch::Finding>& fs) {
    QStringList out;
    for (const auto& f : fs) out << f.type;
    return out;
}

void put16(QByteArray& b, quint16 v) { b.append(char(v >> 8)); b.append(char(v & 0xff)); }
void put32(QByteArray& b, quint32 v) { put16(b, quint16(v >> 16)); put16(b, quint16(v & 0xffff)); }

QByteArray offer(quint32 xid, quint32 server, quint32 router, QList<quint32> dns, int msgType = 2) {
    QByteArray p;
    p.append(char(2)); p.append(char(1)); p.append(char(6)); p.append(char(0));
    put32(p, xid);
    put16(p, 0); put16(p, 0x8000);
    put32(p, 0); put32(p, ip("192.168.1.77")); put32(p, 0); put32(p, 0);
    p.append(QByteArray(16 + 64 + 128, '\0'));
    put32(p, 0x63825363);
    p.append(char(53)); p.append(char(1)); p.append(char(msgType));
    if (server) { p.append(char(54)); p.append(char(4)); put32(p, server); }
    if (router) { p.append(char(3)); p.append(char(4)); put32(p, router); }
    if (!dns.isEmpty()) {
        p.append(char(6)); p.append(char(4 * dns.size()));
        for (quint32 d : dns) put32(p, d);
    }
    p.append(char(255));
    return p;
}

DhcpOffer parsed(const QByteArray& packet, quint32 xid, quint32 from) {
    const auto o = parseDhcpOffer(packet, xid, from);
    return o ? *o : DhcpOffer{};
}

QByteArray v6bytes(const char* text) {
    const Q_IPV6ADDR a = QHostAddress(QString::fromLatin1(text)).toIPv6Address();
    return QByteArray(reinterpret_cast<const char*>(a.c), 16);
}

QByteArray routerAdvert(quint16 lifetime, const QByteArray& srcMac, QList<const char*> dns,
                        const char* prefix = nullptr) {
    QByteArray m;
    m.append(char(134)); m.append(char(0)); put16(m, 0);
    m.append(char(64)); m.append(char(0)); put16(m, lifetime);
    put32(m, 0); put32(m, 0);
    if (!srcMac.isEmpty()) { m.append(char(1)); m.append(char(1)); m += srcMac; }
    if (prefix) {
        m.append(char(3)); m.append(char(4)); m.append(char(64)); m.append(char(0xc0));
        put32(m, 86400); put32(m, 14400); put32(m, 0);
        m += v6bytes(prefix);
    }
    if (!dns.isEmpty()) {
        m.append(char(25)); m.append(char(1 + 2 * dns.size())); put16(m, 0); put32(m, 3600);
        for (const char* d : dns) m += v6bytes(d);
    }
    return m;
}

}  // namespace

class WatchTests : public QObject {
    Q_OBJECT
private slots:
    // ── ARP frames ───────────────────────────────────────────────────────────
    void arpFramesAreBuiltAndRead() {
        const QByteArray req = buildArpRequest(kOwnMac, kOwnIp, kRouter);
        QCOMPARE(req.size(), 60);
        QCOMPARE(req.left(6), QByteArray(6, '\xff'));
        const auto p = parseArpFrame(req);
        QVERIFY(p);
        QCOMPARE(p->op, quint16(ArpPacket::Request));
        QCOMPARE(p->senderMac, kOwnMac);
        QCOMPARE(p->senderIp, kOwnIp);
        QCOMPARE(p->targetIp, kRouter);

        // The repair names the router in the ARP part but comes from this box.
        const QByteArray fix = buildArpAnnouncement(kOwnMac, kRouterMac, kRouter, mac("cc:cc:cc:cc:cc:01"),
                                                    ip("192.168.1.50"));
        QCOMPARE(fix.left(6), mac("cc:cc:cc:cc:cc:01"));
        QCOMPARE(fix.mid(6, 6), kOwnMac);
        const auto f = parseArpFrame(fix);
        QCOMPARE(f->op, quint16(ArpPacket::Reply));
        QCOMPARE(f->senderMac, kRouterMac);
        QCOMPARE(f->senderIp, kRouter);
        QCOMPARE(f->targetIp, kRouter);      // gratuitous: target repeats the sender
        QCOMPARE(f->targetMac, kRouterMac);
        QCOMPARE(buildArpAnnouncement(kOwnMac, kRouterMac, kRouter).left(6), QByteArray(6, '\xff'));

        QByteArray tagged = req.left(12) + QByteArray("\x81\x00\x00\x05", 4) + req.mid(12);
        QCOMPARE(parseArpFrame(tagged)->targetIp, kRouter);
        QByteArray ipv4 = req;
        ipv4[12] = 0x08; ipv4[13] = 0x00;
        QVERIFY(!parseArpFrame(ipv4));
        QVERIFY(!parseArpFrame(req.left(30)));
        QCOMPARE(macText(kRouterMac), QStringLiteral("aa:aa:aa:aa:aa:01"));
        QVERIFY(macFromText(QStringLiteral("aa:aa:aa")).isEmpty());
    }

    // ── ARP watch ────────────────────────────────────────────────────────────
    void newDevicesAreLearnedFirstThenReported() {
        ArpWatch w(kOwnIp, kOwnMac, kRouter, 0);
        QVERIFY(w.observe(claim(kRouter, kRouterMac), 1000).isEmpty());
        QVERIFY(w.observe(claim(ip("192.168.1.10"), mac("cc:00:00:00:00:10")), 2000).isEmpty());
        QCOMPARE(w.gatewayMac(), kRouterMac);
        const auto later = w.observe(claim(ip("192.168.1.11"), mac("cc:00:00:00:00:11")), 11 * kMin);
        QCOMPARE(types(later), QStringList{"new_device"});
        QCOMPARE(later.first().severity, QStringLiteral("low"));
        QVERIFY(w.observe(claim(ip("192.168.1.11"), mac("cc:00:00:00:00:11")), 12 * kMin).isEmpty());
        QCOMPARE(w.devices().size(), 3);

        // An earlier run's devices end the first look at once.
        ArpWatch again(kOwnIp, kOwnMac, kRouter, 100 * kMin);
        again.restore(w.devices());
        QCOMPARE(again.gatewayMac(), kRouterMac);
        QVERIFY(again.observe(claim(ip("192.168.1.10"), mac("cc:00:00:00:00:10")), 100 * kMin + 1).isEmpty());
        QCOMPARE(types(again.observe(claim(ip("192.168.1.12"), mac("cc:00:00:00:00:12")), 100 * kMin + 2)),
                 QStringList{"new_device"});
    }

    void aDeviceAnsweringForTheRouterIsCaught() {
        ArpWatch w(kOwnIp, kOwnMac, kRouter, 0);
        w.observe(claim(kRouter, kRouterMac), 1000);
        // The impostor speaks: nothing yet, it could be a new router.
        QVERIFY(w.observe(claim(kRouter, kEvilMac), 20000).isEmpty());
        QVERIFY(w.gatewayImpostor(20000).isEmpty());
        // The real router answers again: both are live, so one is lying.
        const auto found = w.observe(claim(kRouter, kRouterMac), 25000);
        QVERIFY(found.isEmpty());   // the router's own claim raises nothing...
        const auto lie = w.observe(claim(kRouter, kEvilMac), 26000);   // ...the impostor's next one does
        QCOMPARE(types(lie), QStringList{"router_impersonated"});
        QCOMPARE(lie.first().severity, QStringLiteral("high"));
        QCOMPARE(lie.first().trueMac, kRouterMac);
        QVERIFY(lie.first().description.contains(macText(kEvilMac)));
        QCOMPARE(w.gatewayImpostor(27000), kEvilMac);
        QCOMPARE(w.gatewayMac(), kRouterMac);
        for (const auto& d : w.devices())
            if (d.ip == kRouter) QCOMPARE(d.mac, kRouterMac);   // the believed binding is the real one

        // Reported once per half hour, however often it lies.
        QVERIFY(w.observe(claim(kRouter, kEvilMac), 30000).isEmpty());
        // The impostor was never listed as a new device under the router's address.
        QCOMPARE(w.devices().size(), 1);
        // The impostor stops: so does the repair.
        w.observe(claim(kRouter, kRouterMac), 60000);
        QVERIFY(w.gatewayImpostor(30000 + 61000).isEmpty());
    }

    void aReplacedRouterIsNotTreatedAsAnAttack() {
        ArpWatch w(kOwnIp, kOwnMac, kRouter, 0);
        w.observe(claim(kRouter, kRouterMac), 1000);
        const QByteArray newRouter = mac("b0:bb:bb:bb:bb:02");
        // Swapped quickly: the new one appears 30 s after the old one's last word.
        QVERIFY(w.observe(claim(kRouter, newRouter), 31000).isEmpty());
        QVERIFY(w.gatewayImpostor(32000).isEmpty());   // never push the old one back
        // The old one never returns; after a few minutes the change is reported once and adopted.
        const auto changed = w.observe(claim(kRouter, newRouter), 1000 + 4 * kMin);
        QCOMPARE(types(changed), QStringList{"router_changed"});
        QCOMPARE(changed.first().severity, QStringLiteral("medium"));
        QCOMPARE(w.gatewayMac(), newRouter);
        QVERIFY(w.observe(claim(kRouter, newRouter), 6 * kMin).isEmpty());
        QVERIFY(w.gatewayImpostor(6 * kMin).isEmpty());
    }

    void twoDevicesOnOneAddressAndOneOnMany() {
        ArpWatch w(kOwnIp, kOwnMac, kRouter, 0);
        const quint32 tv = ip("192.168.1.30");
        w.observe(claim(tv, mac("cc:00:00:00:00:30")), 1000);
        QVERIFY(w.observe(claim(tv, mac("d0:00:00:00:00:30")), 2000).isEmpty());   // could be a hand-over
        const auto conflict = w.observe(claim(tv, mac("cc:00:00:00:00:30")), 3000);
        QCOMPARE(types(conflict), QStringList{"address_conflict"});
        QCOMPARE(conflict.first().severity, QStringLiteral("medium"));
        QVERIFY(w.observe(claim(tv, mac("d0:00:00:00:00:30")), 4000).isEmpty());   // once per half hour

        ArpWatch h(kOwnIp, kOwnMac, kRouter, 0);
        QStringList seen;
        for (int i = 0; i < 4; ++i)
            seen += types(h.observe(claim(ip("192.168.1.100") + quint32(i), kEvilMac), 1000 + i * 1000));
        QCOMPARE(seen, QStringList{"address_hoarding"});
        QVERIFY(!types(h.observe(claim(ip("192.168.1.104"), kEvilMac), 5000)).contains("address_hoarding"));   // once a day
    }

    void ownAddressProbesAndOwnFrames() {
        ArpWatch w(kOwnIp, kOwnMac, kRouter, 0);
        const auto mine = w.observe(claim(kOwnIp, kEvilMac), 1000);
        QCOMPARE(types(mine), QStringList{"address_conflict"});
        QCOMPARE(mine.first().severity, QStringLiteral("high"));
        ArpPacket probe = claim(0, mac("cc:00:00:00:00:44"), ArpPacket::Request);
        QVERIFY(w.observe(probe, 2000).isEmpty());
        QVERIFY(w.observe(claim(kOwnIp, kOwnMac), 3000).isEmpty());
        ArpPacket bogus = claim(ip("192.168.1.9"), QByteArray(6, '\xff'));
        QVERIFY(w.observe(bogus, 4000).isEmpty());
        QCOMPARE(w.devices().size(), 0);
    }

    // ── DHCP ─────────────────────────────────────────────────────────────────
    void dhcpDiscoverIsWellFormed() {
        const QByteArray chaddr = mac("02:12:34:56:78:9a");
        const QByteArray p = buildDhcpDiscover(0xdeadbeef, chaddr);
        QCOMPARE(p.size(), 300);
        QCOMPARE(quint8(p[0]), quint8(1));
        QCOMPARE(p.mid(4, 4), QByteArray("\xde\xad\xbe\xef", 4));
        QCOMPARE(quint8(p[10]), quint8(0x80));   // broadcast flag
        QCOMPARE(p.mid(28, 6), chaddr);
        QCOMPARE(p.mid(236, 4), QByteArray("\x63\x82\x53\x63", 4));
        QCOMPARE(p.mid(240, 3), QByteArray("\x35\x01\x01", 3));
    }

    void dhcpOffersAreRead() {
        const auto o = parseDhcpOffer(offer(42, ip("192.168.1.1"), ip("192.168.1.1"),
                                            {ip("192.168.1.1"), ip("9.9.9.9")}), 42, ip("192.168.1.1"));
        QVERIFY(o);
        QCOMPARE(o->server, ip("192.168.1.1"));
        QCOMPARE(o->router, ip("192.168.1.1"));
        QCOMPARE(o->offered, ip("192.168.1.77"));
        QCOMPARE(o->dns, (QList<quint32>{ip("192.168.1.1"), ip("9.9.9.9")}));
        QVERIFY(!parseDhcpOffer(offer(42, ip("192.168.1.1"), 0, {}), 43, 0));          // another probe's
        QVERIFY(!parseDhcpOffer(offer(42, ip("192.168.1.1"), 0, {}, 5), 42, 0));       // an ACK, not an offer
        QByteArray cut = offer(42, ip("192.168.1.1"), ip("192.168.1.1"), {});
        cut.chop(4);
        QVERIFY(!parseDhcpOffer(cut, 42, 0));
        QCOMPARE(parseDhcpOffer(offer(7, 0, 0, {}), 7, ip("10.0.0.1"))->server, ip("10.0.0.1"));
    }

    void dhcpOffersAreJudged() {
        const quint32 rogue = ip("192.168.1.66");
        const DhcpOffer good = parsed(offer(1, kRouter, kRouter, {kRouter}), 1, kRouter);
        const DhcpOffer bad = parsed(offer(1, rogue, rogue, {rogue}), 1, rogue);
        QVERIFY(judgeDhcpOffers({good, good}, kRouter, 0).isEmpty());
        QVERIFY(judgeDhcpOffers({}, kRouter, 0).isEmpty());

        const auto both = judgeDhcpOffers({good, bad, bad}, kRouter, 0);
        QCOMPARE(both.size(), 1);
        QCOMPARE(both.first().severity, QStringLiteral("high"));
        QCOMPARE(both.first().subject, QStringLiteral("192.168.1.66"));
        QVERIFY(both.first().description.contains("192.168.1.66 as the router"));

        // Another server alone, handing out the right router: maybe set up on purpose.
        const DhcpOffer other = parsed(offer(1, ip("192.168.1.5"), kRouter, {ip("192.168.1.5")}), 1, ip("192.168.1.5"));
        const auto alone = judgeDhcpOffers({other}, kRouter, 0);
        QCOMPARE(alone.first().severity, QStringLiteral("medium"));
        QVERIFY(judgeDhcpOffers({other}, kRouter, ip("192.168.1.5")).isEmpty());   // confirmed by the owner

        const DhcpOffer turned = parsed(offer(1, kRouter, rogue, {kRouter}), 1, kRouter);
        const auto t = judgeDhcpOffers({turned}, kRouter, 0);
        QCOMPARE(t.size(), 1);
        QCOMPARE(t.first().severity, QStringLiteral("high"));
    }

    // ── IPv6 router advertisements ───────────────────────────────────────────
    void routerAdvertsAreRead() {
        const QHostAddress from(QStringLiteral("fe80::1"));
        const auto ra = parseRouterAdvert(routerAdvert(1800, kRouterMac, {"2001:db8::53", "2001:db8::54"},
                                                       "2001:db8:1::"), from);
        QVERIFY(ra);
        QCOMPARE(ra->lifetime, quint16(1800));
        QCOMPARE(ra->mac, kRouterMac);
        QCOMPARE(ra->dns.size(), 2);
        QCOMPARE(ra->dns.first(), QHostAddress(QStringLiteral("2001:db8::53")));
        QCOMPARE(ra->prefixes, QStringList{"2001:db8:1::/64"});
        QByteArray zero = routerAdvert(1800, kRouterMac, {});
        zero[17] = 0;   // an option of length 0
        QVERIFY(!parseRouterAdvert(zero, from));
        QByteArray solicit = routerAdvert(0, {}, {});
        solicit[0] = char(133);
        QVERIFY(!parseRouterAdvert(solicit, from));
    }

    void aNewIpv6RouterIsReported() {
        RaWatch w(0, kOwnMac);
        const QHostAddress router(QStringLiteral("fe80::1")), evil(QStringLiteral("fe80::666"));
        QVERIFY(w.observe(*parseRouterAdvert(routerAdvert(1800, kRouterMac, {"2001:db8::53"}), router), 1000).isEmpty());
        const auto rogue = w.observe(*parseRouterAdvert(routerAdvert(0, kEvilMac, {"fe80::666"}), evil), 11 * kMin);
        QCOMPARE(rogue.size(), 1);
        QCOMPARE(rogue.first().type, QStringLiteral("rogue_router"));
        QCOMPARE(rogue.first().severity, QStringLiteral("high"));
        QVERIFY(rogue.first().description.contains("naming fe80::666 as DNS"));
        // Says nothing and offers nothing: ignored.
        QVERIFY(w.observe(*parseRouterAdvert(routerAdvert(0, mac("cc:00:00:00:00:01"), {}),
                                             QHostAddress(QStringLiteral("fe80::7"))), 12 * kMin).isEmpty());
        const auto dns = w.observe(*parseRouterAdvert(routerAdvert(1800, kRouterMac, {"2001:db8::99"}), router), 13 * kMin);
        QCOMPARE(dns.size(), 1);
        QCOMPARE(dns.first().type, QStringLiteral("router_dns_changed"));
        // This box's own advertisements are never news.
        QVERIFY(w.observe(*parseRouterAdvert(routerAdvert(1800, kOwnMac, {}), QHostAddress(QStringLiteral("fe80::2"))),
                          14 * kMin).isEmpty());

        RaWatch again(20 * kMin);
        again.restore(w.routers());
        QVERIFY(again.observe(*parseRouterAdvert(routerAdvert(1800, kRouterMac, {"2001:db8::99"}), router),
                              20 * kMin + 1).isEmpty());
    }

    // ── Incidents and routes ─────────────────────────────────────────────────
    void incidentsMergeAndPersist() {
        QTemporaryDir dir;
        const QString path = dir.filePath(QStringLiteral("incidents.json"));
        IncidentLog log(path);
        bool isNew = false;
        const QJsonObject a = log.add("router_impersonated", "high", "192.168.1.1", "first", 1000, &isNew);
        QVERIFY(isNew);
        const QJsonObject b = log.add("router_impersonated", "high", "192.168.1.1", "again", 2000, &isNew);
        QVERIFY(!isNew);
        QCOMPARE(b["id"].toInt(), a["id"].toInt());
        QCOMPARE(b["count"].toInt(), 2);
        QCOMPARE(b["description"].toString(), QStringLiteral("again"));
        log.add("new_device", "low", "192.168.1.40", "new", 3000, &isNew);
        QVERIFY(isNew);
        QCOMPARE(log.openCount(), 2);
        QVERIFY(log.acknowledge(a["id"].toInt()));
        QVERIFY(!log.acknowledge(999));
        log.add("router_impersonated", "high", "192.168.1.1", "after ack", 4000, &isNew);
        QVERIFY(isNew);   // an acknowledged incident is closed: this is a new one
        log.add("new_device", "low", "192.168.1.40", "much later", 3000 + IncidentLog::kMergeMs + 1, &isNew);
        QVERIFY(isNew);

        IncidentLog reread(path);
        reread.load();
        QCOMPARE(reread.all().size(), 4);
        QCOMPARE(reread.all().first().toObject()["description"].toString(), QStringLiteral("much later"));
        const QJsonObject next = reread.add("x", "low", "y", "z", 9000);
        QCOMPARE(next["id"].toInt(), 5);
        QCOMPARE(reread.acknowledgeAll(), 4);
        QCOMPARE(reread.openCount(), 0);
    }

    void theDefaultRouteIsReadFromTheKernel() {
        const QByteArray table =
            "Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n"
            "wlan0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\n"
            "eth0\t00000000\t0101A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0\n"
            "eth0\t0001A8C0\t00000000\t0001\t0\t0\t100\t00FFFFFF\t0\t0\t0\n"
            "tun0\t00000000\t0100000A\t0002\t0\t0\t1\t00000000\t0\t0\t0\n";   // not up
        const DefaultRoute r = parseDefaultRoute(table);
        QCOMPARE(r.interface, QStringLiteral("eth0"));
        QCOMPARE(r.gateway, QHostAddress(QStringLiteral("192.168.1.1")));
        QVERIFY(parseDefaultRoute("Iface\tDestination\n").gateway.isNull());
    }
};

QTEST_GUILESS_MAIN(WatchTests)
#include "WatchTests.moc"
