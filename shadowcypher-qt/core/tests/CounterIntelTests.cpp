#include "CounterIntel.h"
#include <QJsonObject>
#include <QTest>

using namespace shadow;

namespace {
QJsonObject neigh(const char* ip, const char* mac) {
    return {{"ip", QString::fromLatin1(ip)}, {"mac", QString::fromLatin1(mac)}, {"interface", "wlan0"}};
}
}  // namespace

class CounterIntelTests : public QObject {
    Q_OBJECT
private slots:
    void localResolvers() {
        QVERIFY(isLocalResolver("127.0.0.53"));
        QVERIFY(isLocalResolver("10.1.2.3"));
        QVERIFY(isLocalResolver("192.168.1.1"));
        QVERIFY(isLocalResolver("172.16.0.1"));
        QVERIFY(isLocalResolver("172.31.255.254"));
        QVERIFY(isLocalResolver("::1"));
        QVERIFY(isLocalResolver("fe80::1%wlan0"));
        QVERIFY(isLocalResolver("fd00::53"));
        QVERIFY(isLocalResolver("169.254.1.1"));
        // 172.* outside 172.16/12 is the public internet
        QVERIFY(!isLocalResolver("172.15.0.1"));
        QVERIFY(!isLocalResolver("172.32.0.1"));
        QVERIFY(!isLocalResolver("172.217.16.142"));
        QVERIFY(!isLocalResolver("1.1.1.1"));
        QVERIFY(!isLocalResolver("2606:4700:4700::1111"));
        QVERIFY(!isLocalResolver("not-an-address"));
    }

    void resolvConf() {
        const QByteArray text = "# generated\nnameserver 127.0.0.53\noptions edns0\nsearch lan\n"
                                "  nameserver   9.9.9.9  \n";
        QCOMPARE(parseResolvConf(text), QStringList({"127.0.0.53", "9.9.9.9"}));
        QVERIFY(onlyResolvedStub({"127.0.0.53"}));
        QVERIFY(resolverIsLocalOnly({"127.0.0.1"}));
        QVERIFY(resolverIsLocalOnly({"127.0.2.1", "::1"}));
        QVERIFY(!resolverIsLocalOnly({}));
        QVERIFY(!resolverIsLocalOnly({"127.0.0.53"}));
        QVERIFY(!resolverIsLocalOnly({"127.0.0.54"}));
        QVERIFY(!resolverIsLocalOnly({"127.0.0.1", "9.9.9.9"}));   // the second server leaks
        QVERIFY(!resolverIsLocalOnly({"192.168.1.1"}));
        QVERIFY(!onlyResolvedStub({"127.0.0.53", "9.9.9.9"}));
        QVERIFY(!onlyResolvedStub({}));
    }

    void resolvectl() {
        const QByteArray text = "Global:\n"
                                "Link 2 (enp0s3): 10.0.2.3\n"
                                "Link 3 (wlan0): 192.168.1.1 fe80::1%3 1.1.1.1#cloudflare-dns.com\n"
                                "Link 4 (tun0):\n";
        QCOMPARE(parseResolvectlDns(text),
                 QStringList({"10.0.2.3", "192.168.1.1", "fe80::1%3", "1.1.1.1"}));
    }

    void neighboursClean() {
        const QJsonArray table{neigh("192.168.1.1", "aa:aa:aa:aa:aa:01"),
                               neigh("192.168.1.20", "bb:bb:bb:bb:bb:02"),
                               // the router's IPv6 address shares its MAC: not a sign of anything
                               QJsonObject{{"ip", "fe80::1"}, {"mac", "aa:aa:aa:aa:aa:01"}}};
        const NeighVerdict v = judgeNeighbours(table, "192.168.1.1");
        QCOMPARE(v.kind, NeighVerdict::Clean);
        QCOMPARE(v.gatewayMac, QString("aa:aa:aa:aa:aa:01"));
    }

    void neighboursSpoofed() {
        // The attacker answered for the router: its own IP and the router's share a MAC.
        const QJsonArray table{neigh("192.168.1.1", "ee:ee:ee:ee:ee:66"),
                               neigh("192.168.1.66", "ee:ee:ee:ee:ee:66"),
                               neigh("192.168.1.20", "bb:bb:bb:bb:bb:02")};
        const NeighVerdict v = judgeNeighbours(table, "192.168.1.1");
        QCOMPARE(v.kind, NeighVerdict::Suspicious);
        QCOMPARE(v.sharedWith, QStringList({"192.168.1.66"}));
    }

    void neighboursUnknown() {
        const QJsonArray table{neigh("192.168.1.20", "bb:bb:bb:bb:bb:02")};
        QCOMPARE(judgeNeighbours(table, "192.168.1.1").kind, NeighVerdict::Unknown);  // router not in table
        QCOMPARE(judgeNeighbours(table, "").kind, NeighVerdict::Unknown);             // no default route
    }

    void tlsVerdicts() {
        TlsObservation o;
        QCOMPARE(judgeTlsInterception(o, "www.google.com").status, QString("unknown"));

        o.connected = true; o.verified = true; o.issuerOrg = "Google Trust Services";
        QCOMPARE(judgeTlsInterception(o, "www.google.com").status, QString("ok"));

        o.issuerOrg = "Fortinet"; o.verified = false;
        QCOMPARE(judgeTlsInterception(o, "www.google.com").status, QString("alert"));
        o.verified = true;   // a CA the interceptor installed on this machine
        QCOMPARE(judgeTlsInterception(o, "www.google.com").status, QString("alert"));
        QVERIFY(judgeTlsInterception(o, "www.google.com").detail.contains("trust store"));

        o.issuerOrg = "Google Trust Services LLC"; o.verified = false; o.error = "expired";
        QCOMPARE(judgeTlsInterception(o, "www.google.com").status, QString("warning"));
    }
};

QTEST_GUILESS_MAIN(CounterIntelTests)
#include "CounterIntelTests.moc"
