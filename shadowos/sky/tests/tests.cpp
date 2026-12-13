// Tests for shadowos-sky: what it reads from the kernel, what it makes of
// it, and that drawing it touches no more of the screen than it says.
#include "Machine.h"
#include "Owners.h"
#include "Picture.h"
#include "Sky.h"
#include "Sockets.h"
#include "Thrift.h"

#include <QtTest>
#include <algorithm>
#include <arpa/inet.h>
#include <cmath>
#include <cstring>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

using namespace sky;

namespace {

Address at(const char *text) {
    Address address;
    address.v6 = std::strchr(text, ':') != nullptr;
    if (inet_pton(address.v6 ? AF_INET6 : AF_INET, text, address.bytes.data()) != 1)
        qFatal("not an address: %s", text);
    return address;
}

constexpr uint32_t User = 1000;
constexpr uint32_t Tor = 43;

// A connection as the kernel would list it. The socket's number doubles as
// the number of the program that holds it.
Socket tcp(uint64_t cookie, const char *remote, uint16_t remotePort, uint64_t sent = 0, uint64_t received = 0,
           uint32_t program = 1) {
    Socket s;
    s.cookie = cookie;
    s.protocol = IPPROTO_TCP;
    s.state = StateEstablished;
    s.uid = User;
    s.inode = program;
    s.localPort = uint16_t(40000 + cookie);
    s.remotePort = remotePort;
    s.remote = at(remote);
    s.counted = true;
    s.sent = sent;
    s.received = received;
    return s;
}

Socket udp(uint64_t cookie, const char *remote, uint16_t remotePort, uint32_t program = 1) {
    Socket s = tcp(cookie, remote, remotePort, 0, 0, program);
    s.protocol = IPPROTO_UDP;
    s.counted = false;
    return s;
}

std::string named(uint32_t, uint32_t inode) {
    static const char *const names[] = {"", "browser", "mail", "player"};
    return inode < 4 ? names[inode] : "other";
}

const std::array<uint8_t, 16> Key = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16};

double apart(const Place &a, const Place &b) { return std::hypot(a.x - b.x, a.y - b.y); }

}   // namespace

class SkyTests : public QObject {
    Q_OBJECT

private slots:
    // ── Addresses and ports ─────────────────────────────────────────────────

    void anAddressIsHereNearOrFar_data() {
        QTest::addColumn<QString>("address");
        QTest::addColumn<int>("reach");
        const auto row = [](const char *address, Reach reach) {
            QTest::newRow(address) << QString::fromLatin1(address) << int(reach);
        };
        row("127.0.0.1", Reach::Here);
        row("127.255.255.254", Reach::Here);
        row("::1", Reach::Here);
        row("::ffff:127.0.0.1", Reach::Here);
        row("10.0.0.1", Reach::Near);
        row("172.16.0.1", Reach::Near);
        row("172.31.255.255", Reach::Near);
        row("192.168.1.1", Reach::Near);
        row("169.254.10.10", Reach::Near);
        row("100.64.0.1", Reach::Near);
        row("fe80::1", Reach::Near);
        row("fd12:3456::1", Reach::Near);
        row("::ffff:192.168.1.1", Reach::Near);
        row("172.32.0.1", Reach::Far);
        row("100.128.0.1", Reach::Far);
        row("9.9.9.9", Reach::Far);
        row("203.0.113.7", Reach::Far);
        row("2001:db8::7", Reach::Far);
        row("::ffff:9.9.9.9", Reach::Far);
        row("0.0.0.0", Reach::Nowhere);
        row("224.0.0.251", Reach::Nowhere);
        row("255.255.255.255", Reach::Nowhere);
        row("::", Reach::Nowhere);
        row("ff02::1", Reach::Nowhere);
    }
    void anAddressIsHereNearOrFar() {
        QFETCH(QString, address);
        QFETCH(int, reach);
        QCOMPARE(int(reachOf(at(address.toLatin1().constData()))), reach);
    }

    void aPortSaysWhetherAConnectionIsSealed() {
        QCOMPARE(sealOf(IPPROTO_TCP, 443), Seal::Sealed);
        QCOMPARE(sealOf(IPPROTO_TCP, 22), Seal::Sealed);
        QCOMPARE(sealOf(IPPROTO_TCP, 993), Seal::Sealed);
        QCOMPARE(sealOf(IPPROTO_TCP, 80), Seal::Open);
        QCOMPARE(sealOf(IPPROTO_TCP, 21), Seal::Open);
        QCOMPARE(sealOf(IPPROTO_TCP, 23), Seal::Open);
        QCOMPARE(sealOf(IPPROTO_TCP, 49152), Seal::Unknown);
        QCOMPARE(sealOf(IPPROTO_UDP, 443), Seal::Sealed);
        QCOMPARE(sealOf(IPPROTO_UDP, 51820), Seal::Sealed);
        QCOMPARE(sealOf(IPPROTO_UDP, 53), Seal::Open);
        QCOMPARE(sealOf(IPPROTO_UDP, 123), Seal::Open);
        // The same number means something else on the other protocol.
        QCOMPARE(sealOf(IPPROTO_UDP, 22), Seal::Unknown);
    }

    void aModeIsKnownByItsName() {
        QCOMPARE(modeNamed("ghost"), Mode::Ghost);
        QCOMPARE(modeNamed("privacy"), Mode::Privacy);
        QCOMPARE(modeNamed("gaming"), Mode::Gaming);
        QCOMPARE(modeNamed("dev"), Mode::Dev);
        QCOMPARE(modeNamed("pentest"), Mode::Pentest);
        QCOMPARE(modeNamed("normal"), Mode::Normal);
        QCOMPARE(modeNamed("something else"), Mode::Normal);
        QVERIFY(throughTor(Mode::Ghost) && throughTor(Mode::Privacy));
        QVERIFY(!throughTor(Mode::Normal) && !throughTor(Mode::Gaming) && !throughTor(Mode::Pentest));
    }

    // ── What is made of a look ──────────────────────────────────────────────

    void aConnectionBecomesAPlaceAProgramAndALink() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 443)}, {}, {}, named, Mode::Normal);
        QCOMPARE(sky.links().size(), size_t(1));
        QCOMPARE(sky.hosts().size(), size_t(1));
        QCOMPARE(sky.programs().size(), size_t(1));
        const Link &link = sky.links().at(1);
        QCOMPARE(link.program, std::string("browser"));
        QCOMPARE(link.seal, Seal::Sealed);
        QVERIFY(link.fresh && !link.inbound && !link.reaching && !link.veiled && !link.guard);
        const Host &host = sky.hosts().at(at("203.0.113.7"));
        QCOMPARE(host.reach, Reach::Far);
        QCOMPARE(host.live, 1);
        QVERIFY(!host.open && !host.inbound);
        QCOMPARE(sky.programs().at("browser").live, 1);
    }

    void thisMachineAndNowhereAreNotPlaces() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "127.0.0.1", 8080), tcp(2, "::1", 443), udp(3, "224.0.0.251", 5353)}, {}, {}, named, Mode::Normal);
        QVERIFY(sky.links().empty());
        QVERIFY(sky.hosts().empty());
        QVERIFY(sky.programs().empty());
    }

    void theMachineTalkingToItselfByItsNetworkAddressIsNotAPlace() {
        Sky sky(Key);
        Socket own = tcp(1, "192.168.1.5", 8080);
        own.local = at("192.168.1.5");
        Socket neighbour = tcp(2, "192.168.1.6", 8080);
        neighbour.local = at("192.168.1.5");
        Socket gone = tcp(3, "192.168.1.5", 9090, 10, 10);
        gone.local = at("192.168.1.5");
        sky.look(1, {}, {}, {}, named, Mode::Normal);
        sky.look(2, {own, neighbour}, {}, {gone}, named, Mode::Normal);
        QCOMPARE(sky.links().size(), size_t(1));
        QVERIFY(sky.links().count(2));
        QCOMPARE(sky.hosts().size(), size_t(1));
        QVERIFY(sky.takeGlimpses().empty());
    }

    void aSocketTheKernelIsClosingIsNotShown() {
        Sky sky(Key);
        Socket orphan = tcp(1, "203.0.113.7", 443);
        orphan.inode = 0;
        sky.look(1, {orphan}, {}, {}, named, Mode::Normal);
        QVERIFY(sky.links().empty());
    }

    void aPlainPortMarksThePlaceOpen() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 80)}, {}, {}, named, Mode::Normal);
        QCOMPARE(sky.links().at(1).seal, Seal::Open);
        QVERIFY(sky.hosts().at(at("203.0.113.7")).open);
    }

    void aConnectionToAListeningPortCameIn() {
        Sky sky(Key);
        Socket visitor = tcp(1, "198.51.100.9", 51515);
        visitor.localPort = 22;
        sky.look(1, {visitor}, {22}, {}, named, Mode::Normal);
        const Link &link = sky.links().at(1);
        QVERIFY(link.inbound);
        // Judged by the port it came in on, not the one it came from.
        QCOMPARE(link.seal, Seal::Sealed);
        QVERIFY(sky.hosts().at(at("198.51.100.9")).inbound);
    }

    void aConnectionNotYetAnsweredIsReaching() {
        Sky sky(Key);
        Socket asking = tcp(1, "203.0.113.7", 443);
        asking.state = StateReaching;
        sky.look(1, {asking}, {}, {}, named, Mode::Normal);
        QVERIFY(sky.links().at(1).reaching);
        QCOMPARE(sky.links().at(1).level, 0);
    }

    void aLocalNetworkAddressLiesOnTheShore() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "192.168.1.20", 445)}, {}, {}, named, Mode::Normal);
        const Host &host = sky.hosts().at(at("192.168.1.20"));
        QCOMPARE(host.reach, Reach::Near);
        QCOMPARE(host.place.y, 1.0);
    }

    void aConnectionNobodyCanBeNamedForHasNoLantern() {
        Sky sky(Key);
        const auto nobody = [](uint32_t, uint32_t) { return std::string(); };
        sky.look(1, {tcp(1, "203.0.113.7", 443)}, {}, {}, nobody, Mode::Normal);
        QCOMPARE(sky.links().size(), size_t(1));
        QVERIFY(sky.links().at(1).program.empty());
        QVERIFY(sky.programs().empty());
    }

    // ── What a connection carries ───────────────────────────────────────────

    void whatWasCarriedBeforeTheFirstLookIsNotCounted() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 443, 5'000'000, 900'000'000)}, {}, {}, named, Mode::Normal);
        QCOMPARE(sky.hosts().at(at("203.0.113.7")).carried, uint64_t(0));
        QCOMPARE(sky.links().at(1).level, 0);
        QCOMPARE(sky.links().at(1).up, 0.0);
    }

    void whatIsCarriedBetweenLooksIsCounted() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 443, 1000, 1000)}, {}, {}, named, Mode::Normal);
        sky.look(2, {tcp(1, "203.0.113.7", 443, 3000, 101'000)}, {}, {}, named, Mode::Normal);
        const Link &link = sky.links().at(1);
        QVERIFY(!link.fresh);
        // Smoothed: six tenths of the newest second.
        QCOMPARE(link.up, 2000 * 0.6);
        QCOMPARE(link.down, 100'000 * 0.6);
        QCOMPARE(link.level, 2);
        QCOMPARE(sky.hosts().at(at("203.0.113.7")).carried, uint64_t(102'000));
    }

    void aConnectionMadeSinceTheLastLookCountsInFull() {
        Sky sky(Key);
        sky.look(1, {}, {}, {}, named, Mode::Normal);
        sky.look(2, {tcp(1, "203.0.113.7", 443, 700, 4300)}, {}, {}, named, Mode::Normal);
        QCOMPARE(sky.hosts().at(at("203.0.113.7")).carried, uint64_t(5000));
    }

    void aThreadBrightensAtOnceAndDimsSlowly() {
        Sky sky(Key);
        uint64_t received = 0;
        const auto look = [&](double now, uint64_t more) {
            received += more;
            sky.look(now, {tcp(1, "203.0.113.7", 443, 0, received)}, {}, {}, named, Mode::Normal);
            return sky.links().at(1).level;
        };
        QCOMPARE(look(1, 0), 0);
        QCOMPARE(look(2, 2'000'000), 3);
        // Nothing more is carried. The smoothed rate is still that of a busy
        // thread at the next look; from then on it stays as bright for eight
        // seconds, and goes down a step every eight after that.
        for (int now = 3; now <= 11; ++now)
            QCOMPARE(look(now, 0), 3);
        for (int now = 12; now <= 20; ++now)
            QCOMPARE(look(now, 0), 2);
        for (int now = 21; now <= 29; ++now)
            QCOMPARE(look(now, 0), 1);
        QCOMPARE(look(30, 0), 0);
        // And up again in one look.
        QCOMPARE(look(31, 2'000'000), 3);
    }

    void aDatagramSocketIsShownWithoutACount() {
        Sky sky(Key);
        sky.look(1, {udp(1, "203.0.113.53", 53)}, {}, {}, named, Mode::Normal);
        const Link &link = sky.links().at(1);
        QVERIFY(link.datagram && !link.counted && !link.reaching);
        QCOMPARE(link.level, 1);
        QCOMPARE(link.seal, Seal::Open);
    }

    // ── What has gone ───────────────────────────────────────────────────────

    void aPlaceGlowsOnForAWhileAndIsThenForgotten() {
        Sky sky(Key);
        const Address place = at("203.0.113.7");
        sky.look(1, {tcp(1, "203.0.113.7", 443)}, {}, {}, named, Mode::Normal);
        sky.look(2, {}, {}, {}, named, Mode::Normal);
        QVERIFY(sky.links().empty());
        QCOMPARE(sky.hosts().at(place).live, 0);
        QVERIFY(sky.faded(sky.hosts().at(place)) < 0.01);
        sky.look(1 + Sky::Afterglow / 2, {}, {}, {}, named, Mode::Normal);
        QVERIFY(std::abs(sky.faded(sky.hosts().at(place)) - 0.5) < 0.01);
        sky.look(2 + Sky::Afterglow, {}, {}, {}, named, Mode::Normal);
        QVERIFY(sky.hosts().empty());
    }

    void ghostModeKeepsNoRecordOfWhereTheMachineHasBeen() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "192.168.1.20", 445)}, {}, {}, named, Mode::Ghost);
        QCOMPARE(sky.hosts().size(), size_t(1));
        sky.look(2, {}, {}, {}, named, Mode::Ghost);
        QVERIFY(sky.hosts().empty());
    }

    void aProgramsLanternLingersForAMoment() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 443)}, {}, {}, named, Mode::Normal);
        sky.look(2, {}, {}, {}, named, Mode::Normal);
        QCOMPARE(sky.programs().at("browser").live, 0);
        sky.look(20, {}, {}, {}, named, Mode::Normal);
        QCOMPARE(sky.programs().size(), size_t(1));
        sky.look(23, {}, {}, {}, named, Mode::Normal);
        QVERIFY(sky.programs().empty());
    }

    void aConnectionThatCameAndWentBetweenLooksIsAGlimpse() {
        Sky sky(Key);
        sky.look(1, {}, {}, {}, named, Mode::Normal);
        const Socket answered = tcp(7, "203.0.113.7", 80, 120, 4000);
        const Socket ignored = tcp(8, "198.51.100.9", 443, 0, 0);
        sky.look(2, {}, {}, {answered, ignored}, named, Mode::Normal);
        const std::vector<Glimpse> glimpses = sky.takeGlimpses();
        QCOMPARE(glimpses.size(), size_t(2));
        QVERIFY(glimpses[0].answered);
        QCOMPARE(glimpses[0].seal, Seal::Open);
        QVERIFY(!glimpses[1].answered);
        // Taken once.
        QVERIFY(sky.takeGlimpses().empty());
        // What answered leaves its place glowing; what did not leaves nothing.
        QVERIFY(sky.hosts().count(at("203.0.113.7")));
        QVERIFY(!sky.hosts().count(at("198.51.100.9")));
        QCOMPARE(sky.hosts().at(at("203.0.113.7")).carried, uint64_t(4120));
    }

    void aConnectionThatWasShownIsNoGlimpseWhenItEnds() {
        Sky sky(Key);
        const Socket shown = tcp(1, "203.0.113.7", 443, 10, 10);
        sky.look(1, {shown}, {}, {}, named, Mode::Normal);
        sky.look(2, {}, {}, {shown}, named, Mode::Normal);
        QVERIFY(sky.takeGlimpses().empty());
    }

    void aPortScanIsAFewGlimpsesNotThousands() {
        Sky sky(Key);
        sky.look(1, {}, {}, {}, named, Mode::Normal);
        std::vector<Socket> ended;
        for (uint64_t i = 0; i < 5000; ++i)
            ended.push_back(tcp(100 + i, "198.51.100.9", uint16_t(1 + i)));
        sky.look(2, {}, {}, ended, named, Mode::Normal);
        QCOMPARE(sky.takeGlimpses().size(), size_t(24));
    }

    // ── Through Tor ─────────────────────────────────────────────────────────

    void inATorModeAProgramsConnectionIsVeiledAndTorsOwnIsTheGuard() {
        Sky sky(Key, Tor);
        Socket guard = tcp(1, "185.220.101.4", 9001);
        guard.uid = Tor;
        guard.inode = 99;
        sky.look(1, {guard, tcp(2, "203.0.113.7", 443), tcp(3, "192.168.1.20", 445)}, {}, {}, named, Mode::Privacy);

        const Link &out = sky.links().at(1);
        QVERIFY(out.guard && !out.veiled);
        QCOMPARE(out.program, std::string("tor"));
        QCOMPARE(out.seal, Seal::Sealed);
        QVERIFY(sky.hosts().at(at("185.220.101.4")).guard);
        // Tor is the way out, not one of the programs.
        QVERIFY(!sky.programs().count("tor"));

        const Link &app = sky.links().at(2);
        QVERIFY(app.veiled && !app.guard);
        QVERIFY(sky.hosts().at(at("203.0.113.7")).veiled);

        // The local network is not reached through Tor.
        QVERIFY(!sky.links().at(3).veiled);
        QVERIFY(!sky.hosts().at(at("192.168.1.20")).veiled);
    }

    void outsideATorModeNothingIsVeiled() {
        Sky sky(Key, Tor);
        Socket relay = tcp(1, "185.220.101.4", 9001);
        relay.uid = Tor;
        relay.inode = 99;
        sky.look(1, {relay, tcp(2, "203.0.113.7", 443)}, {}, {}, named, Mode::Normal);
        QVERIFY(!sky.links().at(1).guard);
        QVERIFY(!sky.links().at(2).veiled);
    }

    void inATorModeADatagramToAFarPlaceNeverArrives() {
        Sky sky(Key, Tor);
        sky.look(1, {udp(1, "203.0.113.53", 53), udp(2, "192.168.1.1", 53)}, {}, {}, named, Mode::Ghost);
        QVERIFY(sky.links().at(1).reaching);
        QVERIFY(!sky.links().at(2).reaching);
    }

    // ── Where a place lies ──────────────────────────────────────────────────

    void aPlaceLiesWhereTheKeyPutsIt() {
        const Sky mine(Key);
        std::array<uint8_t, 16> other = Key;
        other[0] ^= 1;
        const Sky theirs(other);
        const Address place = at("203.0.113.7");
        // The same today and tomorrow.
        QCOMPARE(apart(mine.placeOf(place, Reach::Far), Sky(Key).placeOf(place, Reach::Far)), 0.0);
        // Somewhere else in anybody else's sky: over many places, no nearer
        // than two points picked at random would be.
        double total = 0;
        int inside = 0;
        for (int i = 1; i <= 200; ++i) {
            Address address = at("0.0.0.0");
            address.bytes = {uint8_t(20 + i % 150), uint8_t(i * 7), uint8_t(i * 13), uint8_t(i)};
            const Place a = mine.placeOf(address, Reach::Far), b = theirs.placeOf(address, Reach::Far);
            total += apart(a, b);
            inside += a.x >= 0 && a.x <= 1 && a.y >= 0 && a.y <= 1;
        }
        QCOMPARE(inside, 200);
        QVERIFY2(total / 200 > 0.3, qPrintable(QString::number(total / 200)));
    }

    void placesOfOneNetworkGather() {
        const Sky sky(Key);
        const Place a = sky.placeOf(at("151.101.1.140"), Reach::Far);
        const Place b = sky.placeOf(at("151.101.65.140"), Reach::Far);
        QVERIFY(apart(a, b) > 0);
        QVERIFY2(apart(a, b) < 0.26, qPrintable(QString::number(apart(a, b))));
        const Place six = sky.placeOf(at("2606:4700::6810:84e5"), Reach::Far);
        const Place seven = sky.placeOf(at("2606:4700:10::ac43:1"), Reach::Far);
        QVERIFY2(apart(six, seven) < 0.26, qPrintable(QString::number(apart(six, seven))));
    }

    // ── When the picture has to be drawn again ──────────────────────────────

    void theFaceChangesWithWhatIsShownAndNotWithEveryByte() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 443, 0, 0)}, {}, {}, named, Mode::Normal);
        sky.look(2, {tcp(1, "203.0.113.7", 443, 0, 20'000)}, {}, {}, named, Mode::Normal);
        const uint64_t before = sky.face();
        sky.look(3, {tcp(1, "203.0.113.7", 443, 0, 41'000)}, {}, {}, named, Mode::Normal);
        QCOMPARE(sky.face(), before);
        sky.look(4, {tcp(1, "203.0.113.7", 443, 0, 60'000), tcp(2, "198.51.100.9", 443)}, {}, {}, named, Mode::Normal);
        QVERIFY(sky.face() != before);
        const uint64_t withTwo = sky.face();
        sky.look(5, {tcp(1, "203.0.113.7", 443, 0, 80'000), tcp(2, "198.51.100.9", 443)}, {}, {}, named, Mode::Ghost);
        QVERIFY(sky.face() != withTwo);
    }

    void restingForgetsEverything() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 443, 0, 0)}, {}, {}, named, Mode::Normal);
        sky.rest(Mode::Gaming);
        QCOMPARE(sky.mode(), Mode::Gaming);
        QVERIFY(sky.hosts().empty() && sky.links().empty() && sky.programs().empty());
        // And the next look counts no history, like the first.
        sky.look(50, {tcp(1, "203.0.113.7", 443, 9'000'000, 9'000'000)}, {}, {}, named, Mode::Normal);
        QCOMPARE(sky.hosts().at(at("203.0.113.7")).carried, uint64_t(0));
    }

    // ── The picture ─────────────────────────────────────────────────────────

    void thePictureHasAThreadForEveryLink() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 443), tcp(2, "203.0.113.7", 443), tcp(3, "192.168.1.20", 445, 0, 0, 2)}, {}, {}, named, Mode::Normal);
        Picture picture;
        picture.resize(QSize(640, 400), 1.5);
        QCOMPARE(picture.pixels(), QSize(960, 600));
        QImage still;
        picture.still(&still, sky, true);
        QCOMPARE(still.size(), QSize(960, 600));
        QCOMPARE(still.format(), QImage::Format_RGB32);
        QCOMPARE(picture.threads().size(), size_t(3));
        for (const Thread &thread : picture.threads()) {
            QCOMPARE(thread.points.size(), thread.along.size());
            QVERIFY(thread.along.last() > 50);
            for (const QPointF &point : thread.points)
                QVERIFY(QRectF(0, 0, 640, 400).contains(point));
        }

        // A connection adds light and takes none away.
        Sky empty(Key);
        empty.look(1, {}, {}, {}, named, Mode::Normal);
        QImage bare;
        Picture().still(&bare, empty, true);    // not sized: nothing to draw into
        QVERIFY(bare.isNull() || bare.size().isEmpty());
        Picture again;
        again.resize(QSize(640, 400), 1.5);
        again.still(&bare, empty, true);
        qint64 brighter = 0;
        for (int y = 0; y < still.height(); ++y) {
            for (int x = 0; x < still.width(); ++x) {
                const QRgb with = still.pixel(x, y), without = bare.pixel(x, y);
                QVERIFY(qRed(with) >= qRed(without) - 40 && qBlue(with) >= qBlue(without) - 40);
                brighter += qGreen(with) > qGreen(without) + 8;
            }
        }
        QVERIFY2(brighter > 500, qPrintable(QString::number(brighter)));
    }

    void ghostModeDrawsNothingOfWhereAVeiledConnectionLeads() {
        Sky sky(Key, Tor);
        Socket guard = tcp(1, "185.220.101.4", 9001);
        guard.uid = Tor;
        const std::vector<Socket> sockets = {guard, tcp(2, "203.0.113.7", 443)};
        const auto lightAt = [&](Mode mode) {
            Sky seen(Key, Tor);
            seen.look(1, sockets, {}, {}, named, mode);
            Picture picture;
            picture.resize(QSize(800, 500), 1);
            QImage still;
            picture.still(&still, seen, false);
            // Where the veiled place would be drawn: the star's own spot.
            const Place place = seen.hosts().at(at("203.0.113.7")).place;
            const double top = std::max(64.0, 0.07 * 500), bottom = (0.78 - 0.12) * 500;
            const QPoint spot(int(0.04 * 800 + 0.92 * 800 * place.x), int(top + (bottom - top) * place.y));
            int most = 0;
            for (int dy = -5; dy <= 5; ++dy)
                for (int dx = -5; dx <= 5; ++dx)
                    most = std::max(most, qGray(still.pixel(spot + QPoint(dx, dy))));
            return most;
        };
        // Privacy mode shows it as a ring; ghost mode shows the sky as it is without it.
        QVERIFY2(lightAt(Mode::Privacy) > lightAt(Mode::Ghost) + 30,
                 qPrintable(QStringLiteral("%1 against %2").arg(lightAt(Mode::Privacy)).arg(lightAt(Mode::Ghost))));
    }

    void beadsRunOnlyWhereSomethingFlows() {
        Sky sky(Key);
        sky.look(1, {tcp(1, "203.0.113.7", 443, 0, 0), tcp(2, "198.51.100.9", 443, 0, 0)}, {}, {}, named, Mode::Normal);
        Picture picture;
        picture.resize(QSize(800, 500), 1);
        QImage still;
        picture.still(&still, sky, true);
        Motion motion;
        motion.follow(picture.threads());
        // Each new thread sends one bead up, and then nothing moves.
        QVERIFY(motion.moving());
        for (int i = 0; i < 400; ++i)
            motion.advance(0.033, 1);
        QVERIFY(!motion.moving());

        // One of the two starts to carry.
        sky.look(2, {tcp(1, "203.0.113.7", 443, 0, 500'000), tcp(2, "198.51.100.9", 443, 0, 0)}, {}, {}, named, Mode::Normal);
        picture.carry(sky);
        motion.follow(picture.threads());
        QVERIFY(motion.moving());
        QVERIFY(!motion.advance(0.5, 1).isEmpty());

        // And stops. The smoothed rate takes some ten looks to fall under a
        // thread's worth of carrying.
        for (int now = 3; now < 18; ++now)
            sky.look(now, {tcp(1, "203.0.113.7", 443, 0, 500'000), tcp(2, "198.51.100.9", 443, 0, 0)}, {}, {}, named, Mode::Normal);
        picture.carry(sky);
        motion.follow(picture.threads());
        for (int i = 0; i < 400; ++i)
            motion.advance(0.033, 1);
        QVERIFY(!motion.moving());
        QVERIFY(motion.advance(0.033, 1).isEmpty());
    }

    // The compositor is told which pixels changed and redraws only those, and
    // a frame is brought up to date by putting the still part back there. If
    // a bead ever drew outside what was reported, it would leave a trail.
    void aFrameDiffersFromTheStillPartOnlyWhereItSaysItDoes_data() {
        QTest::addColumn<double>("scale");
        QTest::newRow("one pixel to a unit") << 1.0;
        QTest::newRow("one and a half") << 1.5;
        QTest::newRow("two") << 2.0;
    }
    void aFrameDiffersFromTheStillPartOnlyWhereItSaysItDoes() {
        QFETCH(double, scale);
        Sky sky(Key);
        const auto sockets = [](uint64_t bytes) {
            return std::vector<Socket>{tcp(1, "203.0.113.7", 443, bytes / 7, bytes), tcp(2, "198.51.100.9", 80, bytes, bytes / 3),
                                       tcp(3, "192.168.1.20", 445, bytes / 50, bytes / 40, 2), tcp(4, "9.9.9.9", 853, 0, bytes * 3, 3)};
        };
        sky.look(1, sockets(0), {}, {}, named, Mode::Normal);
        sky.look(2, sockets(400'000), {}, {}, named, Mode::Normal);
        Picture picture;
        picture.resize(QSize(700, 440), scale);
        QImage still;
        picture.still(&still, sky, true);
        Motion motion;
        motion.follow(picture.threads());
        const Socket passing = tcp(9, "203.0.113.200", 443, 10, 10);
        sky.look(3, sockets(800'000), {}, {passing}, named, Mode::Normal);
        for (const Glimpse &glimpse : sky.takeGlimpses())
            motion.glimpse(picture.glimpse(sky, glimpse), glimpse.answered);

        QImage frame = still.copy();
        const QRect all = frame.rect();
        int painted = 0;
        for (int beat = 0; beat < 150; ++beat) {
            const QRegion touched = motion.advance(0.033, scale) & all;
            for (const QRect &rect : touched)
                for (int y = rect.top(); y <= rect.bottom(); ++y)
                    std::memcpy(frame.scanLine(y) + rect.left() * 4, still.constScanLine(y) + rect.left() * 4, size_t(rect.width()) * 4);
            motion.paint(&frame, scale);
            for (int y = 0; y < frame.height(); ++y) {
                const QRgb *is = reinterpret_cast<const QRgb *>(frame.constScanLine(y));
                const QRgb *was = reinterpret_cast<const QRgb *>(still.constScanLine(y));
                for (int x = 0; x < frame.width(); ++x) {
                    if (is[x] == was[x])
                        continue;
                    ++painted;
                    if (!touched.contains(QPoint(x, y)))
                        QFAIL(qPrintable(QStringLiteral("beat %1: pixel %2,%3 changed outside what was reported").arg(beat).arg(x).arg(y)));
                }
            }
        }
        QVERIFY2(painted > 1000, qPrintable(QString::number(painted)));
    }

    // ── What the compositor is told ─────────────────────────────────────────

    // Only the squares that differ from the picture before go to the
    // compositor: all of it the first time and after a change of size.
    void onlyWhatChangedInAPictureIsReported() {
        QImage image(200, 136, QImage::Format_RGB32);   // three tiles and a bit by two and a bit
        image.fill(Qt::black);
        Marks marks;
        QCOMPARE(changedSince(image, &marks), QRegion(image.rect()));
        QVERIFY(changedSince(image, &marks).isEmpty());

        // One pixel: the tile it lies in.
        image.setPixel(3, 2, qRgb(1, 0, 0));
        QCOMPARE(changedSince(image, &marks), QRegion(QRect(0, 0, 64, 64)));
        QVERIFY(changedSince(image, &marks).isEmpty());

        // In the corner, where the tiles are cut off by the edge.
        image.setPixel(199, 135, qRgb(0, 0, 9));
        QCOMPARE(changedSince(image, &marks), QRegion(QRect(192, 128, 8, 8)));

        // The same light one pixel further on is a change too.
        image.setPixel(3, 2, qRgb(0, 0, 0));
        image.setPixel(4, 2, qRgb(1, 0, 0));
        QCOMPARE(changedSince(image, &marks), QRegion(QRect(0, 0, 64, 64)));

        // Two tiles side by side are one piece.
        image.setPixel(70, 70, qRgb(5, 5, 5));
        image.setPixel(130, 70, qRgb(5, 5, 5));
        const QRegion pair = changedSince(image, &marks);
        QCOMPARE(pair, QRegion(QRect(64, 64, 128, 64)));
        QCOMPARE(pair.rectCount(), 1);

        // Most of it changed: one piece.
        image.fill(Qt::darkBlue);
        QCOMPARE(changedSince(image, &marks), QRegion(image.rect()));

        QImage wider(264, 136, QImage::Format_RGB32);
        wider.fill(Qt::darkBlue);
        QCOMPARE(changedSince(wider, &marks), QRegion(wider.rect()));
        QVERIFY(changedSince(wider, &marks).isEmpty());
    }

    // A connection more: the picture before and the picture after differ only
    // where the compositor is told they do, and that is a small part of it.
    void aNewPictureDiffersFromTheOneBeforeOnlyWhereItSaysItDoes() {
        Sky sky(Key, Tor);
        const std::vector<Socket> before = {tcp(1, "203.0.113.7", 443, 0, 0), tcp(2, "192.168.1.20", 445, 0, 0, 2)};
        std::vector<Socket> after = before;
        after.push_back(tcp(3, "9.9.9.9", 853, 0, 0, 3));
        sky.look(1, before, {}, {}, named, Mode::Normal);
        Picture picture;
        picture.resize(QSize(960, 540), 1);
        QImage was;
        picture.still(&was, sky, true);
        Marks marks;
        QCOMPARE(changedSince(was, &marks), QRegion(was.rect()));

        sky.look(2, after, {}, {}, named, Mode::Normal);
        QImage is;
        picture.still(&is, sky, true);
        const QRegion changed = changedSince(is, &marks);
        QVERIFY(!changed.isEmpty());
        qint64 told = 0;
        for (const QRect &rect : changed)
            told += qint64(rect.width()) * rect.height();
        QVERIFY2(told * 4 < qint64(is.width()) * is.height(), qPrintable(QString::number(told)));
        for (int y = 0; y < is.height(); ++y) {
            const QRgb *a = reinterpret_cast<const QRgb *>(was.constScanLine(y));
            const QRgb *b = reinterpret_cast<const QRgb *>(is.constScanLine(y));
            for (int x = 0; x < is.width(); ++x)
                if (a[x] != b[x] && !changed.contains(QPoint(x, y)))
                    QFAIL(qPrintable(QStringLiteral("pixel %1,%2 changed outside what was reported").arg(x).arg(y)));
        }
    }

    // Beads that are taken away where they are leave their pixels to be
    // drawn again: stopped, or gone with the thread they were on.
    void beadsTakenAwayLeaveTheirPixelsToBeDrawnAgain() {
        Sky sky(Key, Tor);
        const auto sockets = [](uint64_t bytes) {
            return std::vector<Socket>{tcp(1, "203.0.113.7", 443, bytes, bytes), tcp(2, "198.51.100.9", 443, bytes, bytes, 2)};
        };
        sky.look(1, sockets(0), {}, {}, named, Mode::Normal);
        sky.look(2, sockets(500'000), {}, {}, named, Mode::Normal);
        Picture picture;
        picture.resize(QSize(700, 440), 1);
        QImage still;
        picture.still(&still, sky, false);
        Motion motion;
        motion.follow(picture.threads());
        QVERIFY(motion.left(1).isEmpty());
        for (int beat = 0; beat < 60; ++beat)
            motion.advance(0.033, 1);
        QImage frame = still.copy();
        motion.paint(&frame, 1);
        QVERIFY(frame != still);

        const auto lit = [&](const QRegion &left) {
            for (int y = 0; y < frame.height(); ++y)
                for (int x = 0; x < frame.width(); ++x)
                    if (frame.pixel(x, y) != still.pixel(x, y) && !left.contains(QPoint(x, y)))
                        return false;
            return true;
        };

        // Stopped: every bead's pixels are in what is left, and none is painted any more.
        Motion stopped = motion;
        stopped.stop();
        QVERIFY(lit(stopped.left(1)));
        QVERIFY(stopped.left(1).isEmpty());
        QImage after = still.copy();
        stopped.paint(&after, 1);
        QCOMPARE(after, still);
        // The threads still carry: moved on again, they send new ones.
        QVERIFY(stopped.moving());

        // The threads are gone: so are the beads, and where they were is known.
        motion.follow({});
        QVERIFY(lit(motion.left(1)));
        QVERIFY(!motion.moving());
    }

    // ── When the beads rest ─────────────────────────────────────────────────

    void theBeadsRestWhenTheCompositorPaysTooMuchForThem() {
        const double over = Thrift::Budget + 0.2, within = Thrift::Budget / 3;
        Thrift thrift;
        QVERIFY(!thrift.resting(0));
        // Within the budget: never.
        for (int i = 1; i <= 50; ++i)
            thrift.spent(i * Thrift::Every, within);
        QVERIFY(!thrift.resting(100));

        // Once over is a passing thing: a window opened, something was dragged.
        thrift.spent(102, over);
        QVERIFY(!thrift.resting(102));
        thrift.spent(104, within);
        thrift.spent(106, over);
        QVERIFY(!thrift.resting(106));
        // Twice running is not.
        thrift.spent(108, over);
        QVERIFY(thrift.resting(108));
        QVERIFY(thrift.resting(108 + Thrift::FirstRest - 0.1));
        QVERIFY(!thrift.resting(108 + Thrift::FirstRest));
    }

    void theyRestLongerEachTimeItIsNoBetter() {
        const double over = Thrift::Budget * 3;
        Thrift thrift;
        double now = 0, rest = Thrift::FirstRest;
        for (int round = 0; round < 12; ++round) {
            thrift.begin();
            for (int i = 0; i < Thrift::Patience; ++i) {
                QVERIFY(!thrift.resting(now));
                now += Thrift::Every;
                thrift.spent(now, over);
            }
            QVERIFY(thrift.resting(now + rest - 0.1));
            QVERIFY(!thrift.resting(now + rest));
            now += rest;
            rest = std::min(rest * 2, Thrift::LongestRest);
        }
        QCOMPARE(rest, Thrift::LongestRest);

        // A good while within the budget, and the next rest is a short one again.
        thrift.begin();
        for (int i = 0; i < Thrift::Settled; ++i) {
            now += Thrift::Every;
            thrift.spent(now, 0.01);
        }
        for (int i = 0; i < Thrift::Patience; ++i) {
            now += Thrift::Every;
            thrift.spent(now, over);
        }
        QVERIFY(thrift.resting(now + Thrift::FirstRest - 0.1));
        QVERIFY(!thrift.resting(now + Thrift::FirstRest));
    }

    void whatWasCountedIsForgottenWhenTheBeadsStartAgain() {
        Thrift thrift;
        thrift.spent(2, 1.0);
        // They stopped by themselves, and move again an hour later.
        thrift.begin();
        thrift.spent(3602, 1.0);
        QVERIFY(!thrift.resting(3602));
        thrift.spent(3604, 1.0);
        QVERIFY(thrift.resting(3604));
    }

    // On its battery the machine keeps the beads still. A mouse's battery
    // running down says nothing about the machine.
    void onlyTheMachinesOwnBatteryCounts() {
        QTemporaryDir folder;
        QVERIFY(folder.isValid());
        const QByteArray supplies = QFile::encodeName(folder.path());
        const auto supply = [&](const char *name, const char *type, const char *status, const char *scope = nullptr) {
            QDir().mkpath(folder.path() + "/" + name);
            const auto write = [&](const char *file, const char *text) {
                QFile out(folder.path() + "/" + name + "/" + file);
                QVERIFY(out.open(QIODevice::WriteOnly | QIODevice::Truncate));
                out.write(text);
                out.write("\n");
            };
            write("type", type);
            if (status)
                write("status", status);
            if (scope)
                write("scope", scope);
        };
        // A desktop machine: nothing listed, or only the mains.
        QVERIFY(!onBattery(supplies.constData()));
        supply("AC", "Mains", nullptr);
        QVERIFY(!onBattery(supplies.constData()));

        supply("BAT0", "Battery", "Charging");
        QVERIFY(!onBattery(supplies.constData()));
        supply("hidpp_battery_0", "Battery", "Discharging", "Device");
        QVERIFY(!onBattery(supplies.constData()));

        supply("BAT0", "Battery", "Discharging");
        QVERIFY(onBattery(supplies.constData()));
        supply("BAT0", "Battery", "Discharging", "System");
        QVERIFY(onBattery(supplies.constData()));

        supply("BAT0", "Battery", "Full");
        QVERIFY(!onBattery(supplies.constData()));
        supply("BAT0", "Battery", "Not charging");
        QVERIFY(!onBattery(supplies.constData()));

        QVERIFY(!onBattery("/nonexistent/shadowos-sky"));
    }

    // What a process has spent is read from the kernel: this test's own grows
    // by about as much as it works.
    void theProcessorTimeOfAProcessIsRead() {
        QVERIFY(processorTime(0) < 0);
        QVERIFY(processorTime(-5) < 0);
        // No process has this number: the kernel's limit is lower.
        QVERIFY(processorTime(pid_t(0x7ffffff0)) < 0);

        const double before = processorTime(::getpid());
        QVERIFY2(before >= 0, "the kernel did not say what this process has used");
        QElapsedTimer clock;
        clock.start();
        volatile uint64_t work = 1;
        while (clock.elapsed() < 300)
            work = work * 6364136223846793005ULL + 1442695040888963407ULL;
        const double used = processorTime(::getpid()) - before;
        QVERIFY2(used > 0.1 && used < 1.0, qPrintable(QString::number(used)));
    }

    // ── The kernel ──────────────────────────────────────────────────────────

    // A real connection of this test's own, over the loopback: it has to be
    // in the kernel's list with what it carried, belong to this program, and
    // be reported when it ends.
    void theKernelListsAConnectionOfOurOwn() {
        const int listener = ::socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
        sockaddr_in where{};
        where.sin_family = AF_INET;
        where.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        QVERIFY(::bind(listener, reinterpret_cast<sockaddr *>(&where), sizeof where) == 0);
        QVERIFY(::listen(listener, 1) == 0);
        socklen_t length = sizeof where;
        QVERIFY(::getsockname(listener, reinterpret_cast<sockaddr *>(&where), &length) == 0);
        const uint16_t port = ntohs(where.sin_port);

        const int client = ::socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
        QVERIFY(::connect(client, reinterpret_cast<sockaddr *>(&where), sizeof where) == 0);
        const int served = ::accept(listener, nullptr, nullptr);
        QVERIFY(served >= 0);
        const std::string hello(3000, 'x');
        QCOMPARE(::write(client, hello.data(), hello.size()), ssize_t(hello.size()));
        std::string heard(hello.size(), '\0');
        QCOMPARE(::recv(served, heard.data(), heard.size(), MSG_WAITALL), ssize_t(hello.size()));

        SocketTable table;
        std::string why;
        QVERIFY2(table.open(&why), why.c_str());
        std::vector<Socket> sockets;
        std::vector<uint16_t> listening;
        QVERIFY2(table.read(&sockets, &listening, &why), why.c_str());
        if (sockets.empty() && listening.empty())
            QSKIP("the kernel here lists no sockets at all (no inet_diag): nothing to check against");

        QVERIFY(std::find(listening.begin(), listening.end(), port) != listening.end());
        const Socket *ours = nullptr;
        for (const Socket &s : sockets)
            if (s.protocol == IPPROTO_TCP && s.remotePort == port && s.localPort != port)
                ours = &s;
        QVERIFY2(ours, "the connection this test made is not in the kernel's list");
        QCOMPARE(ours->state, StateEstablished);
        QCOMPARE(ours->uid, uint32_t(::getuid()));
        QCOMPARE(reachOf(ours->remote), Reach::Here);
        QVERIFY(ours->counted);
        // The handshake's own byte is counted with the rest.
        QVERIFY2(ours->sent >= hello.size() && ours->sent <= hello.size() + 1, qPrintable(QString::number(ours->sent)));
        struct stat status;
        QVERIFY(::fstat(client, &status) == 0);
        QCOMPARE(ours->inode, uint32_t(status.st_ino));

        // Whose it is: this program's, by the name of its file.
        Owners owners;
        QCOMPARE(owners.self(), uint32_t(::getuid()));
        QVERIFY(owners.nameOf(ours->uid, ours->inode).empty());
        owners.look();
        QCOMPARE(owners.nameOf(ours->uid, ours->inode), std::string("sky-tests"));
        QVERIFY(!owners.nameOf(ours->uid + 1, 12345).empty());

        const uint64_t cookie = ours->cookie;
        ::close(client);
        ::close(served);
        ::close(listener);
        if (table.endedFd() < 0)
            QSKIP("the kernel here does not report endings");
        bool reported = false;
        for (int tries = 0; tries < 50 && !reported; ++tries) {
            std::vector<Socket> ended;
            table.readEnded(&ended);
            for (const Socket &s : ended)
                reported |= s.cookie == cookie;
            if (!reported)
                QTest::qWait(20);
        }
        QVERIFY2(reported, "the end of the connection was not reported");
    }
};

// A QGuiApplication, for the fonts the labels are written in.
QTEST_MAIN(SkyTests)
#include "tests.moc"
