#include "Blocklist.h"
#include "DnsFilter.h"
#include "DnsMessage.h"
#include <QNetworkDatagram>
#include <QSignalSpy>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTest>
#include <QUdpSocket>

using namespace shadow;

namespace {

void add16(QByteArray& w, quint16 v) { w.append(char(v >> 8)); w.append(char(v & 0xff)); }
void add32(QByteArray& w, quint32 v) { add16(w, quint16(v >> 16)); add16(w, quint16(v & 0xffff)); }
quint16 get16(const QByteArray& w, int at) { return quint16((quint8(w[at]) << 8) | quint8(w[at + 1])); }
quint32 get32(const QByteArray& w, int at) { return (quint32(get16(w, at)) << 16) | get16(w, at + 2); }

struct Rr {
    QByteArray owner;    // wire form; empty means a pointer to the question name
    quint16    type;
    quint32    ttl;
    QByteArray rdata;
};

QByteArray ipv4(int a, int b, int c, int d) {
    QByteArray r;
    for (int v : {a, b, c, d}) r.append(char(v));
    return r;
}

// A reply to query (as a resolver would send it), with answers, then authority records.
QByteArray reply(const QByteArray& query, const QList<Rr>& answers, const QList<Rr>& authority = {},
                 int rcode = 0) {
    const auto q = dns::parseQuery(query);
    QByteArray w;
    add16(w, q->id);
    add16(w, quint16(0x8180 | rcode));
    add16(w, 1);
    add16(w, quint16(answers.size()));
    add16(w, quint16(authority.size()));
    add16(w, 0);
    w += query.mid(12, q->questionEnd - 12);
    for (const QList<Rr>* section : {&answers, &authority}) {
        for (const Rr& r : *section) {
            if (r.owner.isEmpty()) add16(w, 0xc00c); else w += r.owner;
            add16(w, r.type);
            add16(w, 1);
            add32(w, r.ttl);
            add16(w, quint16(r.rdata.size()));
            w += r.rdata;
        }
    }
    return w;
}

QByteArray soa(quint32 minimum) {
    QByteArray r = dns::encodeName("ns.example.com") + dns::encodeName("admin.example.com");
    for (quint32 v : {1u, 7200u, 900u, 1209600u}) add32(r, v);
    add32(r, minimum);
    return r;
}

// An upstream that records what it is asked and answers when told to.
struct FakeUpstream : DnsUpstream {
    QList<QByteArray> asked;
    QList<Done>       waiting;
    std::function<QByteArray(const QByteArray&)> answer;   // answers at once when set
    QString           name = QStringLiteral("fake");
    void resolve(const QByteArray& query, Done done) override {
        asked.append(query);
        if (answer) done(answer(query), {});
        else waiting.append(std::move(done));
    }
    QString describe() const override { return name; }
};

struct Asked {
    QByteArray got;
    int        calls = 0;
};

QByteArray ask(DnsFilter& f, const QByteArray& query, const QHostAddress& from = QHostAddress("192.168.1.20"),
               bool tcp = false) {
    Asked a;
    f.handle(query, from, tcp, [&a](const QByteArray& r) { a.got = r; ++a.calls; });
    return a.got;
}

QByteArray firstAddress(const QByteArray& response) {
    // Assumes one question and that the first answer is an A or AAAA record.
    int end = 0;
    dns::readName(response, 12, end);
    int at = end + 4;
    dns::readName(response, at, end);
    const int len = get16(response, end + 8);
    return response.mid(end + 10, len);
}

}  // namespace

class DnsTests : public QObject {
    Q_OBJECT
private slots:
    // ── Wire format ──────────────────────────────────────────────────────────
    void aQueryIsReadWithItsNameInLowerCase() {
        const QByteArray w = dns::buildQuery(0x1234, "Ads.Example.COM", dns::AAAA);
        const auto q = dns::parseQuery(w);
        QVERIFY(q);
        QCOMPARE(q->id, quint16(0x1234));
        QCOMPARE(q->name, QByteArray("ads.example.com"));
        QCOMPARE(q->type, quint16(dns::AAAA));
        QCOMPARE(q->qclass, quint16(1));
        QCOMPARE(q->udpSize, quint16(512));
        QVERIFY(!q->edns);
    }

    void ednsRaisesTheUdpSize() {
        const auto q = dns::parseQuery(dns::buildQuery(1, "example.com", dns::A, true));
        QVERIFY(q);
        QVERIFY(q->edns);
        QCOMPARE(q->udpSize, quint16(1232));
    }

    void malformedQueriesAreRefused() {
        const QByteArray good = dns::buildQuery(7, "example.com", dns::A);
        QVERIFY(!dns::parseQuery(good.left(11)));                // shorter than a header
        QVERIFY(!dns::parseQuery(good.left(good.size() - 1)));   // question cut short
        QByteArray reply = good;
        reply[2] = char(0x81);                                   // QR set: a reply
        QVERIFY(!dns::parseQuery(reply));
        QByteArray two = good;
        two[5] = 2;                                              // two questions, one present
        QVERIFY(!dns::parseQuery(two));
        QByteArray longLabel = good;
        longLabel[12] = char(60);                                // label runs past the end
        QVERIFY(!dns::parseQuery(longLabel));
        QByteArray notify = good;
        notify[2] = char(0x20);                                  // opcode 4, NOTIFY
        QVERIFY(!dns::parseQuery(notify));
    }

    void compressionLoopsAndForwardPointersAreRefused() {
        QByteArray w;
        add16(w, 1); add16(w, 0x0100); add16(w, 1); add16(w, 0); add16(w, 0); add16(w, 0);
        add16(w, 0xc00c);   // points at itself
        add16(w, 1); add16(w, 1);
        QVERIFY(!dns::parseQuery(w));
        QByteArray fwd;
        add16(fwd, 1); add16(fwd, 0x0100); add16(fwd, 1); add16(fwd, 0); add16(fwd, 0); add16(fwd, 0);
        add16(fwd, 0xc012);  // points past itself
        add16(fwd, 1); add16(fwd, 1);
        fwd += dns::encodeName("example.com");
        QVERIFY(!dns::parseQuery(fwd));
    }

    void compressedNamesAreFollowed() {
        const QByteArray q = dns::buildQuery(9, "www.example.com", dns::A);
        QByteArray cnameTarget;
        cnameTarget.append(char(3)); cnameTarget += "cdn";
        add16(cnameTarget, 0xc010);  // "example.com" inside the question
        const QByteArray r = reply(q, {{{}, dns::CNAME, 300, cnameTarget}});
        QCOMPARE(dns::cnameTargets(r), QList<QByteArray>{"cdn.example.com"});
        QVERIFY(dns::answersQuestion(r, "www.example.com", dns::A));
        QVERIFY(!dns::answersQuestion(r, "www.example.com", dns::AAAA));
        QVERIFY(!dns::answersQuestion(r, "example.com", dns::A));
    }

    void blockedNamesGetANullAddressOrNothing() {
        const auto a = dns::parseQuery(dns::buildQuery(0x0a0b, "ads.example.com", dns::A));
        const QByteArray r = dns::blockedResponse(*a);
        QCOMPARE(get16(r, 0), quint16(0x0a0b));
        QVERIFY(get16(r, 2) & 0x8000);
        QCOMPARE(dns::rcodeOf(r), 0);
        QCOMPARE(get16(r, 6), quint16(1));
        QCOMPARE(firstAddress(r), QByteArray(4, '\0'));
        QVERIFY(dns::answersQuestion(r, "ads.example.com", dns::A));

        const auto aaaa = dns::parseQuery(dns::buildQuery(2, "ads.example.com", dns::AAAA));
        QCOMPARE(firstAddress(dns::blockedResponse(*aaaa)), QByteArray(16, '\0'));

        const auto https = dns::parseQuery(dns::buildQuery(3, "ads.example.com", dns::HTTPS, true));
        const QByteArray empty = dns::blockedResponse(*https);
        QCOMPARE(get16(empty, 6), quint16(0));   // no answer
        QCOMPARE(get16(empty, 10), quint16(1));  // but the OPT record, since the query had EDNS
        QCOMPARE(dns::rcodeOf(empty), 0);
    }

    void cacheTimeIsTheShortestTtl() {
        const QByteArray q = dns::buildQuery(1, "example.com", dns::A, true);
        const QByteArray r = reply(q, {{{}, dns::A, 300, ipv4(1, 2, 3, 4)}, {{}, dns::A, 60, ipv4(1, 2, 3, 5)}});
        QCOMPARE(dns::minimumTtl(r), std::optional<quint32>(60));
        const QByteArray aged = dns::withAgedTtls(r, 100, 0x4242);
        QCOMPARE(get16(aged, 0), quint16(0x4242));
        QCOMPARE(dns::minimumTtl(aged), std::optional<quint32>(0));
        QCOMPARE(dns::minimumTtl(dns::withAgedTtls(r, 10, 1)), std::optional<quint32>(50));
    }

    void noSuchNameIsCachedForTheSoaMinimum() {
        const QByteArray q = dns::buildQuery(1, "nothing.example.com", dns::A);
        const QByteArray r = reply(q, {}, {{dns::encodeName("example.com"), dns::SOA, 3600, soa(900)}}, 3);
        QCOMPARE(dns::rcodeOf(r), 3);
        QCOMPARE(dns::minimumTtl(r), std::optional<quint32>(900));
        const QByteArray r2 = reply(q, {}, {{dns::encodeName("example.com"), dns::SOA, 30, soa(900)}}, 3);
        QCOMPARE(dns::minimumTtl(r2), std::optional<quint32>(30));
        QVERIFY(!dns::minimumTtl(reply(q, {})));   // nothing to go on
    }

    void bigUdpRepliesAreCutAndMarked() {
        const QByteArray q = dns::buildQuery(5, "big.example.com", dns::TXT);
        QList<Rr> many;
        for (int i = 0; i < 10; ++i) many.append({{}, dns::TXT, 60, QByteArray(1, char(100)) + QByteArray(100, 'x')});
        const QByteArray r = reply(q, many);
        QVERIFY(r.size() > 512);
        const QByteArray cut = dns::truncatedFor(r, 512);
        QVERIFY(cut.size() <= 512);
        QVERIFY(get16(cut, 2) & 0x0200);   // TC
        QCOMPARE(get16(cut, 6), quint16(0));
        QVERIFY(dns::answersQuestion(cut, "big.example.com", dns::TXT));
        QCOMPARE(dns::truncatedFor(r, 4096), r);
    }

    // ── Lists ────────────────────────────────────────────────────────────────
    void listsInEveryFormatAreRead() {
        const QByteArray text =
            "# StevenBlack-style hosts file\n"
            "127.0.0.1 localhost\n"
            "0.0.0.0 0.0.0.0\n"
            "0.0.0.0 ads.example.com   # inline comment\n"
            "0.0.0.0 Tracker.Example.NET. pixel.example.org\n"
            ":: v6only.example.com\n"
            "plain.example.com\n"
            "||adblock.example.com^\n"
            "||path.example.com/ad.js^\n"
            "||options.example.com^$third-party\n"
            "@@||exception.example.com^\n"
            "page.example.com##.banner\n"
            "! Adblock comment\n"
            "[Adblock Plus 2.0]\n"
            "com\n"
            "bad_name!.example.com\n"
            "10.0.0.1\n";
        const auto r = Blocklist::parse(text);
        QCOMPARE(r.domains, (QList<QByteArray>{"ads.example.com", "tracker.example.net", "pixel.example.org",
                                               "v6only.example.com", "plain.example.com", "adblock.example.com"}));
        QCOMPARE(r.skipped, 9);
    }

    void blockingANameBlocksWhatIsUnderIt() {
        Blocklist b;
        b.addBlocked({"doubleclick.net", "tracker.example.com"}, QStringLiteral("List A"));
        b.addBlocked({"doubleclick.net", "other.example"}, QStringLiteral("List B"));
        QString src;
        QVERIFY(b.blocked("doubleclick.net", &src));
        QCOMPARE(src, QStringLiteral("List A"));
        QVERIFY(b.blocked("ad.g.doubleclick.net"));
        QVERIFY(!b.blocked("notdoubleclick.net"));
        QVERIFY(!b.blocked("example.com"));
        QVERIFY(b.blocked("other.example", &src));
        QCOMPARE(src, QStringLiteral("List B"));
        QCOMPARE(b.size(), 3);

        b.addAllowed("Tracker.Example.com.");
        QVERIFY(!b.blocked("tracker.example.com"));
        QVERIFY(!b.blocked("cdn.tracker.example.com"));
        QCOMPARE(b.allowList(), QStringList{"tracker.example.com"});
    }

    // ── The filter ───────────────────────────────────────────────────────────
    void blockedNamesNeverLeaveTheBox() {
        Blocklist b;
        b.addBlocked({"ads.example.com"}, QStringLiteral("Test list"));
        FakeUpstream up;
        DnsFilter f(&b, &up);
        const QByteArray r = ask(f, dns::buildQuery(77, "img.ads.example.com", dns::A));
        QCOMPARE(get16(r, 0), quint16(77));
        QCOMPARE(firstAddress(r), QByteArray(4, '\0'));
        QVERIFY(up.asked.isEmpty());
        QCOMPARE(f.stats()["blocked"].toInt(), 1);
        QCOMPARE(f.recent().first().toObject()["reason"].toString(), QStringLiteral("Test list"));
        QCOMPARE(f.recent().first().toObject()["result"].toString(), QStringLiteral("blocked"));

        f.setBlockingEnabled(false);
        up.answer = [](const QByteArray& q) { return reply(q, {{{}, dns::A, 60, ipv4(9, 9, 9, 9)}}); };
        QCOMPARE(firstAddress(ask(f, dns::buildQuery(78, "img.ads.example.com", dns::A))), ipv4(9, 9, 9, 9));
    }

    void othersAreLookedUpWithIdZeroThenCached() {
        Blocklist b;
        FakeUpstream up;
        qint64 clock = 1'000'000;
        up.answer = [](const QByteArray& q) { return reply(q, {{{}, dns::A, 120, ipv4(93, 184, 216, 34)}}); };
        DnsFilter f(&b, &up, nullptr, [&clock] { return clock; });

        const QByteArray first = ask(f, dns::buildQuery(0x1111, "example.com", dns::A));
        QCOMPARE(up.asked.size(), 1);
        QCOMPARE(get16(up.asked[0], 0), quint16(0));   // RFC 8484: ID 0 upstream
        QCOMPARE(get16(first, 0), quint16(0x1111));
        QCOMPARE(firstAddress(first), ipv4(93, 184, 216, 34));

        clock += 30'000;
        const QByteArray second = ask(f, dns::buildQuery(0x2222, "EXAMPLE.com", dns::A));
        QCOMPARE(up.asked.size(), 1);                  // from the cache
        QCOMPARE(get16(second, 0), quint16(0x2222));
        QCOMPARE(dns::minimumTtl(second), std::optional<quint32>(90));

        ask(f, dns::buildQuery(3, "example.com", dns::AAAA));
        QCOMPARE(up.asked.size(), 2);                  // another type is another question

        clock += 91'000;
        ask(f, dns::buildQuery(4, "example.com", dns::A));
        QCOMPARE(up.asked.size(), 3);                  // expired
        const QJsonObject s = f.stats();
        QCOMPARE(s["cached"].toInt(), 1);
        QCOMPARE(s["forwarded"].toInt(), 3);
    }

    void theSameQuestionAskedTwiceIsLookedUpOnce() {
        Blocklist b;
        FakeUpstream up;
        DnsFilter f(&b, &up);
        QByteArray r1, r2;
        f.handle(dns::buildQuery(1, "example.com", dns::A), QHostAddress("10.0.0.2"), false,
                 [&r1](const QByteArray& r) { r1 = r; });
        f.handle(dns::buildQuery(2, "example.com", dns::A), QHostAddress("10.0.0.3"), false,
                 [&r2](const QByteArray& r) { r2 = r; });
        QCOMPARE(up.asked.size(), 1);
        QVERIFY(r1.isEmpty() && r2.isEmpty());
        up.waiting.first()(reply(up.asked.first(), {{{}, dns::A, 60, ipv4(1, 1, 1, 1)}}), {});
        QCOMPARE(get16(r1, 0), quint16(1));
        QCOMPARE(get16(r2, 0), quint16(2));
        QCOMPARE(firstAddress(r2), ipv4(1, 1, 1, 1));
        QCOMPARE(f.stats()["clients"].toArray().size(), 2);
    }

    void aTrackerHiddenBehindAnAliasIsBlocked() {
        Blocklist b;
        b.addBlocked({"eulerian.net"}, QStringLiteral("Trackers"));
        FakeUpstream up;
        up.answer = [](const QByteArray& q) {
            return reply(q, {{{}, dns::CNAME, 300, dns::encodeName("shop.eulerian.net")},
                             {dns::encodeName("shop.eulerian.net"), dns::A, 300, ipv4(5, 6, 7, 8)}});
        };
        DnsFilter f(&b, &up);
        const QByteArray r = ask(f, dns::buildQuery(5, "metrics.shop.example", dns::A));
        QCOMPARE(firstAddress(r), QByteArray(4, '\0'));
        QVERIFY(f.recent().first().toObject()["reason"].toString().contains("shop.eulerian.net"));
        // Still blocked when served from the cache.
        QCOMPARE(firstAddress(ask(f, dns::buildQuery(6, "metrics.shop.example", dns::A))), QByteArray(4, '\0'));
        QCOMPARE(up.asked.size(), 1);
    }

    void failuresAndWrongAnswersBecomeServfail() {
        Blocklist b;
        FakeUpstream up;
        DnsFilter f(&b, &up);
        QByteArray got;
        f.handle(dns::buildQuery(8, "example.com", dns::A), QHostAddress("192.168.0.5"), false,
                 [&got](const QByteArray& r) { got = r; });
        up.waiting.takeFirst()({}, QStringLiteral("network down"));
        QCOMPARE(dns::rcodeOf(got), 2);
        QCOMPARE(get16(got, 0), quint16(8));

        // An answer to a different question is not passed on.
        f.handle(dns::buildQuery(9, "example.com", dns::A), QHostAddress("192.168.0.5"), false,
                 [&got](const QByteArray& r) { got = r; });
        up.waiting.takeFirst()(reply(dns::buildQuery(0, "evil.example", dns::A), {{{}, dns::A, 60, ipv4(6, 6, 6, 6)}}), {});
        QCOMPARE(dns::rcodeOf(got), 2);
        QCOMPARE(f.stats()["failed"].toInt(), 2);
    }

    void onlyTheHomeNetworkIsAnswered() {
        Blocklist b;
        FakeUpstream up;
        up.answer = [](const QByteArray& q) { return reply(q, {{{}, dns::A, 60, ipv4(1, 2, 3, 4)}}); };
        DnsFilter f(&b, &up);
        QCOMPARE(dns::rcodeOf(ask(f, dns::buildQuery(1, "example.com", dns::A), QHostAddress("8.8.8.8"))), 5);
        QVERIFY(up.asked.isEmpty());
        for (const char* ok : {"127.0.0.1", "10.1.2.3", "172.16.0.9", "172.31.255.1", "192.168.50.2", "100.64.1.1",
                               "169.254.3.3", "::1", "fd12::5", "fe80::1", "::ffff:192.168.1.9"})
            QVERIFY2(DnsFilter::isLocalClient(QHostAddress(QString::fromLatin1(ok))), ok);
        for (const char* no : {"8.8.8.8", "172.32.0.1", "100.128.0.1", "2001:db8::1", "::ffff:1.1.1.1", "192.169.0.1"})
            QVERIFY2(!DnsFilter::isLocalClient(QHostAddress(QString::fromLatin1(no))), no);
    }

    void homeNamesStayHome() {
        for (const char* home : {"printer", "nas.local", "router.lan", "tv.home.arpa", "box.home",
                                 "5.1.168.192.in-addr.arpa", "1.0.0.10.in-addr.arpa", "3.20.172.in-addr.arpa",
                                 "1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.d.f.ip6.arpa"})
            QVERIFY2(DnsFilter::isHomeName(home), home);
        for (const char* away : {"example.com", "4.4.8.8.in-addr.arpa", "1.0.32.172.in-addr.arpa", "local.example.com"})
            QVERIFY2(!DnsFilter::isHomeName(away), away);

        Blocklist b;
        FakeUpstream up, router;
        router.name = QStringLiteral("router");
        router.answer = [](const QByteArray& q) { return reply(q, {{{}, dns::A, 60, ipv4(192, 168, 1, 40)}}); };
        DnsFilter f(&b, &up);
        QCOMPARE(dns::rcodeOf(ask(f, dns::buildQuery(1, "printer", dns::A))), 3);   // no router set: refused
        f.setLocalUpstream(&router);
        const QByteArray r = ask(f, dns::buildQuery(2, "printer", dns::A));
        QCOMPARE(firstAddress(r), ipv4(192, 168, 1, 40));
        QCOMPARE(get16(r, 0), quint16(2));
        QCOMPARE(router.asked.size(), 1);
        QVERIFY(up.asked.isEmpty());   // never sent out
        QCOMPARE(dns::rcodeOf(ask(f, dns::buildQuery(3, "localhost", dns::A))), 3);
        QCOMPARE(router.asked.size(), 1);
    }

    void encryptedDnsProbesAreAnsweredNo() {
        Blocklist b;
        FakeUpstream up;
        DnsFilter f(&b, &up);
        for (const char* canary : {"use-application-dns.net", "mask.icloud.com", "mask-h2.icloud.com"})
            QCOMPARE(dns::rcodeOf(ask(f, dns::buildQuery(1, canary, dns::A))), 3);
        QVERIFY(up.asked.isEmpty());
    }

    void garbageGetsFormerrOrNothing() {
        Blocklist b;
        FakeUpstream up;
        DnsFilter f(&b, &up);
        QByteArray junk = dns::buildQuery(0x3333, "example.com", dns::A);
        junk.chop(3);
        const QByteArray r = ask(f, junk);
        QCOMPARE(get16(r, 0), quint16(0x3333));
        QCOMPARE(dns::rcodeOf(r), 1);
        QVERIFY(ask(f, QByteArray("\x00\x01", 2)).isEmpty());
        QByteArray answer = junk;
        answer[2] = char(0x80);
        QVERIFY(ask(f, answer).isEmpty());   // a reply is never answered
    }

    void servesOverUdpAndTcp() {
        Blocklist b;
        b.addBlocked({"ads.example.com"}, QStringLiteral("Test"));
        FakeUpstream up;
        QList<Rr> many;
        for (int i = 0; i < 10; ++i) many.append({{}, dns::TXT, 60, QByteArray(1, char(100)) + QByteArray(100, 'x')});
        up.answer = [many](const QByteArray& q) { return reply(q, many); };
        DnsFilter f(&b, &up);
        QVERIFY2(f.listen(QHostAddress::LocalHost, 0), qPrintable(f.errorString()));

        QUdpSocket udp;
        udp.writeDatagram(dns::buildQuery(0x0102, "ads.example.com", dns::A), QHostAddress::LocalHost, f.port());
        QTRY_VERIFY(udp.hasPendingDatagrams());
        const QByteArray blocked = udp.receiveDatagram().data();
        QCOMPARE(get16(blocked, 0), quint16(0x0102));
        QCOMPARE(firstAddress(blocked), QByteArray(4, '\0'));

        udp.writeDatagram(dns::buildQuery(0x0203, "big.example.com", dns::TXT), QHostAddress::LocalHost, f.port());
        QTRY_VERIFY(udp.hasPendingDatagrams());
        const QByteArray cut = udp.receiveDatagram().data();
        QVERIFY(get16(cut, 2) & 0x0200);   // too big for 512 bytes: TC, ask again over TCP

        QTcpSocket tcp;
        tcp.connectToHost(QHostAddress::LocalHost, f.port());
        QVERIFY(tcp.waitForConnected(3000));
        const QByteArray q = dns::buildQuery(0x0304, "big.example.com", dns::TXT);
        QByteArray framed;
        add16(framed, quint16(q.size()));
        tcp.write(framed + q);
        QByteArray in;
        QTRY_VERIFY((in += tcp.readAll(), in.size() >= 2 && in.size() >= 2 + get16(in, 0)));
        const QByteArray full = in.mid(2, get16(in, 0));
        QCOMPARE(get16(full, 0), quint16(0x0304));
        QVERIFY(!(get16(full, 2) & 0x0200));
        QCOMPARE(get16(full, 6), quint16(10));
    }

    void dnsOverHttpsPostsTheQueryAndTriesTheNextResolver() {
        // Two local HTTP servers: the first fails, the second answers.
        QTcpServer bad, good;
        QVERIFY(bad.listen(QHostAddress::LocalHost));
        QVERIFY(good.listen(QHostAddress::LocalHost));
        QByteArray seenRequest;
        auto serve = [](QTcpServer* server, std::function<QByteArray(const QByteArray&)> respond, QByteArray* seen) {
            QObject::connect(server, &QTcpServer::newConnection, server, [server, respond, seen]() {
                QTcpSocket* s = server->nextPendingConnection();
                QObject::connect(s, &QTcpSocket::readyRead, s, [s, respond, seen]() {
                    QByteArray buf = s->property("buf").toByteArray() + s->readAll();
                    s->setProperty("buf", buf);
                    const int headEnd = buf.indexOf("\r\n\r\n");
                    if (headEnd < 0) return;
                    const QByteArray head = buf.left(headEnd).toLower();
                    const int cl = head.indexOf("content-length:");
                    const int len = cl < 0 ? 0 : head.mid(cl + 15, head.indexOf("\r\n", cl) - cl - 15).trimmed().toInt();
                    if (buf.size() < headEnd + 4 + len) return;
                    if (seen) *seen = buf;
                    s->write(respond(buf.mid(headEnd + 4, len)));
                    s->disconnectFromHost();
                });
            });
        };
        serve(&bad, [](const QByteArray&) {
            return QByteArray("HTTP/1.1 500 Oops\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        }, nullptr);
        serve(&good, [](const QByteArray& body) {
            const QByteArray r = reply(body, {{{}, dns::A, 60, ipv4(4, 3, 2, 1)}});
            return QByteArray("HTTP/1.1 200 OK\r\nContent-Type: application/dns-message\r\nConnection: close\r\n"
                              "Content-Length: ") + QByteArray::number(r.size()) + "\r\n\r\n" + r;
        }, &seenRequest);

        DohUpstream doh({QUrl(QStringLiteral("http://127.0.0.1:%1/dns-query").arg(bad.serverPort())),
                         QUrl(QStringLiteral("http://127.0.0.1:%1/dns-query").arg(good.serverPort()))}, 3000);
        QByteArray got;
        QString error = QStringLiteral("unset");
        doh.resolve(dns::buildQuery(0, "example.com", dns::A), [&](const QByteArray& r, const QString& e) {
            got = r;
            error = e;
        });
        QTRY_VERIFY(!got.isEmpty());
        QVERIFY(error.isEmpty());
        QCOMPARE(firstAddress(got), ipv4(4, 3, 2, 1));
        QVERIFY(seenRequest.startsWith("POST /dns-query "));
        QVERIFY(seenRequest.toLower().contains("content-type: application/dns-message"));

        DohUpstream none({QUrl(QStringLiteral("http://127.0.0.1:%1/dns-query").arg(bad.serverPort()))}, 3000);
        error.clear();
        got = "x";
        none.resolve(dns::buildQuery(0, "example.com", dns::A), [&](const QByteArray& r, const QString& e) {
            got = r;
            error = e;
        });
        QTRY_VERIFY(!error.isEmpty());
        QVERIFY(got.isEmpty());
        QVERIFY(error.contains("500"));
    }

    void theRouterIsAskedOverUdpAndStrangersAreIgnored() {
        QUdpSocket router, stranger;
        QVERIFY(router.bind(QHostAddress::LocalHost, 0));
        QVERIFY(stranger.bind(QHostAddress::LocalHost, 0));
        UdpUpstream up(QHostAddress::LocalHost, router.localPort(), 3000);
        QByteArray got;
        up.resolve(dns::buildQuery(0, "printer", dns::A), [&got](const QByteArray& r, const QString&) { got = r; });
        QTRY_VERIFY(router.hasPendingDatagrams());
        const QNetworkDatagram d = router.receiveDatagram();
        const QByteArray answer = reply(d.data(), {{{}, dns::A, 60, ipv4(192, 168, 1, 40)}});
        QByteArray wrongId = answer;
        wrongId[1] = char(wrongId[1] ^ 0x55);
        router.writeDatagram(wrongId, d.senderAddress(), d.senderPort());       // wrong ID
        stranger.writeDatagram(answer, d.senderAddress(), d.senderPort());      // wrong sender
        QTest::qWait(200);
        QVERIFY(got.isEmpty());
        router.writeDatagram(answer, d.senderAddress(), d.senderPort());
        QTRY_VERIFY(!got.isEmpty());
        QCOMPARE(firstAddress(got), ipv4(192, 168, 1, 40));
    }
};

QTEST_GUILESS_MAIN(DnsTests)
#include "DnsTests.moc"
