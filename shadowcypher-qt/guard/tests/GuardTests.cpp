#include "Auth.h"
#include "Guard.h"
#include "Http.h"
#include "Tls.h"
#include "WebServer.h"
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QNetworkAccessManager>
#include <QNetworkCookieJar>
#include <QNetworkReply>
#include <QSignalSpy>
#include <QSslKey>
#include <QTcpServer>
#include <QTemporaryDir>
#include <QTest>

namespace {

using R = DashboardAuth::Result;

struct Outcome {
    bool       done = false;
    R          result = R::Wrong;
    QByteArray token;
    int        wait = 0;
};

DashboardAuth::Done into(Outcome& o) {
    return [&o](R r, const QByteArray& t, int w) { o = Outcome{true, r, t, w}; };
}

Outcome run(std::function<void(DashboardAuth::Done)> call) {
    Outcome o;
    call(into(o));
    if (!QTest::qWaitFor([&o] { return o.done; }, 10000)) qWarning("auth call never finished");
    return o;
}

quint16 freePort() {
    QTcpServer s;
    s.listen(QHostAddress::LocalHost, 0);
    return s.serverPort();
}

struct Reply {
    int        status = 0;
    QByteArray body;
    QJsonObject json;
    QHash<QByteArray, QByteArray> headers;
};

}  // namespace

class GuardTests : public QObject {
    Q_OBJECT
private slots:
    // ── HTTP ─────────────────────────────────────────────────────────────────
    void httpRequestsAreRead() {
        const QByteArray req = "POST /api/login?x=1 HTTP/1.1\r\nHost: box\r\nContent-Type: application/json\r\n"
                               "Cookie: a=1; sc_session=abc.def; b=2\r\nContent-Length: 5\r\n\r\nhello";
        const HttpParse p = parseHttpRequest(req);
        QCOMPARE(p.state, HttpParse::Done);
        QCOMPARE(p.request.method, QByteArray("POST"));
        QCOMPARE(p.request.path, QStringLiteral("/api/login"));
        QCOMPARE(p.request.query, QStringLiteral("x=1"));
        QCOMPARE(p.request.header("content-type"), QByteArray("application/json"));
        QCOMPARE(p.request.cookie("sc_session"), QByteArray("abc.def"));
        QCOMPARE(p.request.body, QByteArray("hello"));
        QCOMPARE(parseHttpRequest(req.left(req.size() - 2)).state, HttpParse::NeedMore);
        QCOMPARE(parseHttpRequest("GET / HTTP/1.1\r\nHost: x").state, HttpParse::NeedMore);
        QCOMPARE(parseHttpRequest("GET / HTTP/1.1\r\nX: " + QByteArray(kMaxHeaderBytes, 'a')).state, HttpParse::TooLarge);
        QCOMPARE(parseHttpRequest("POST / HTTP/1.1\r\nContent-Length: 999999\r\n\r\n").state, HttpParse::TooLarge);
        QCOMPARE(parseHttpRequest("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n").state, HttpParse::Bad);
        QCOMPARE(parseHttpRequest("GET http://evil/ HTTP/1.1\r\n\r\n").state, HttpParse::Bad);
        QCOMPARE(parseHttpRequest("NONSENSE\r\n\r\n").state, HttpParse::Bad);
        QCOMPARE(parseHttpRequest("POST / HTTP/1.1\r\nContent-Length: -4\r\n\r\n").state, HttpParse::Bad);

        const QByteArray resp = httpResponse(404, "text/plain", "nope", {{"X-Test", "1"}});
        QVERIFY(resp.startsWith("HTTP/1.1 404 Not Found\r\n"));
        QVERIFY(resp.contains("Content-Length: 4\r\n"));
        QVERIFY(resp.contains("Content-Security-Policy: default-src 'self'"));
        QVERIFY(resp.contains("X-Frame-Options: DENY"));
        QVERIFY(resp.contains("X-Test: 1\r\n"));
        QVERIFY(resp.endsWith("\r\n\r\nnope"));
    }

    // ── Certificate ──────────────────────────────────────────────────────────
    void theBoxMakesAndKeepsItsOwnCertificate() {
        QTemporaryDir dir;
        QString error;
        const TlsIdentity id = loadOrCreateIdentity(dir.path(), {"shadowcypher.local", "192.168.1.2"}, &error);
        QVERIFY2(!id.key.isNull(), qPrintable(error));
        QCOMPARE(id.key.algorithm(), QSsl::Ec);
        QCOMPARE(id.certificate.subjectInfo(QSslCertificate::CommonName), QStringList{"shadowcypher.local"});
        const auto alt = id.certificate.subjectAlternativeNames();
        QVERIFY(alt.values(QSsl::DnsEntry).contains("shadowcypher.local"));
        QVERIFY(alt.values(QSsl::IpAddressEntry).contains("192.168.1.2"));
        QVERIFY(id.certificate.expiryDate() > QDateTime::currentDateTimeUtc().addYears(9));
        QVERIFY(id.certificate.effectiveDate() < QDateTime::currentDateTimeUtc());
        QCOMPARE(id.fingerprint.size(), 32 * 3 - 1);
        QVERIFY(QFile::permissions(dir.filePath("key.pem")) ==
                (QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ReadUser | QFileDevice::WriteUser));

        const TlsIdentity again = loadOrCreateIdentity(dir.path(), {"other.local"}, &error);
        QCOMPARE(again.fingerprint, id.fingerprint);   // the same one, not a new one each start
        QVERIFY(createIdentity({"a.local"}, &error).fingerprint != id.fingerprint);
    }

    // ── Passwords ────────────────────────────────────────────────────────────
    void setupNeedsTheCodeAndALongEnoughPassword() {
        QTemporaryDir dir;
        const QString authPath = dir.filePath("auth.json"), code1 = dir.filePath("code.txt"),
                      code2 = dir.filePath("boot/shadowcypher-setup.txt");
        QString code;
        {
            DashboardAuth auth(authPath, {code1, code2}, nullptr, {}, 1000);
            QVERIFY(!auth.hasPassword());
            code = auth.setupCode();
            QVERIFY(QRegularExpression("^[A-HJKMNP-Z2-9]{4}-[A-HJKMNP-Z2-9]{4}$").match(code).hasMatch());
            QVERIFY(QFile::exists(code2));
        }
        DashboardAuth auth(authPath, {code1, code2}, nullptr, {}, 1000);
        QCOMPARE(auth.setupCode(), code);   // the same code after a restart

        QCOMPARE(run([&](auto d) { auth.setup("WRNG-CODE", "long enough pw", "10.0.0.5", d); }).result, R::BadCode);
        QCOMPARE(run([&](auto d) { auth.setup(code, "short", "10.0.0.5", d); }).result, R::TooShort);
        QCOMPARE(run([&](auto d) { auth.login("anything", "10.0.0.5", d); }).result, R::NotSet);
        const Outcome ok = run([&](auto d) { auth.setup(code.toLower(), "correct horse battery", "10.0.0.5", d); });
        QCOMPARE(ok.result, R::Ok);
        QVERIFY(auth.valid(ok.token));
        QVERIFY(!QFile::exists(code1) && !QFile::exists(code2));   // the code is gone once used
        QCOMPARE(run([&](auto d) { auth.setup(code, "another long one", "10.0.0.6", d); }).result, R::AlreadySet);
        QVERIFY((QFile::permissions(authPath) & (QFileDevice::ReadOther | QFileDevice::ReadGroup)) == 0);

        DashboardAuth reread(authPath, {code1}, nullptr, {}, 1000);
        QVERIFY(reread.hasPassword());
        QVERIFY(!QFile::exists(code1));
        QCOMPARE(run([&](auto d) { reread.login("correct horse battery", "10.0.0.5", d); }).result, R::Ok);
        QVERIFY(!reread.valid(ok.token));   // sessions do not survive a restart
    }

    void wrongPasswordsLockOutThatAddressOnly() {
        QTemporaryDir dir;
        qint64 now = 1'000'000;
        DashboardAuth auth(dir.filePath("auth.json"), {dir.filePath("code.txt")}, nullptr, [&now] { return now; }, 1000);
        run([&](auto d) { auth.setup(auth.setupCode(), "correct horse battery", "10.0.0.1", d); });
        for (int i = 0; i < DashboardAuth::kFreeAttempts - 1; ++i)
            QCOMPARE(run([&](auto d) { auth.login("wrong", "10.0.0.9", d); }).result, R::Wrong);
        const Outcome fifth = run([&](auto d) { auth.login("wrong", "10.0.0.9", d); });
        QCOMPARE(fifth.result, R::Locked);
        QCOMPARE(fifth.wait, 60);
        // Even the right password waits.
        QCOMPARE(run([&](auto d) { auth.login("correct horse battery", "10.0.0.9", d); }).result, R::Locked);
        // Another device is not affected.
        QCOMPARE(run([&](auto d) { auth.login("correct horse battery", "10.0.0.2", d); }).result, R::Ok);
        now += 61'000;
        const Outcome sixth = run([&](auto d) { auth.login("wrong", "10.0.0.9", d); });
        QCOMPARE(sixth.result, R::Locked);
        QCOMPARE(sixth.wait, 120);   // doubled
        now += 121'000;
        const Outcome back = run([&](auto d) { auth.login("correct horse battery", "10.0.0.9", d); });
        QCOMPARE(back.result, R::Ok);

        now += DashboardAuth::kSessionMs + 1;
        QVERIFY(!auth.valid(back.token));   // twelve hours on
    }

    void changingThePasswordSignsOthersOut() {
        QTemporaryDir dir;
        DashboardAuth auth(dir.filePath("auth.json"), {}, nullptr, {}, 1000);
        const QByteArray a = run([&](auto d) { auth.setup(auth.setupCode(), "first password!", "10.0.0.1", d); }).token;
        const QByteArray b = run([&](auto d) { auth.login("first password!", "10.0.0.2", d); }).token;
        QCOMPARE(run([&](auto d) { auth.changePassword(a, "not it", "second password!", d); }).result, R::Wrong);
        const Outcome changed = run([&](auto d) { auth.changePassword(a, "first password!", "second password!", d); });
        QCOMPARE(changed.result, R::Ok);
        QVERIFY(auth.valid(changed.token));
        QVERIFY(!auth.valid(a));
        QVERIFY(!auth.valid(b));
        QCOMPARE(run([&](auto d) { auth.login("first password!", "10.0.0.3", d); }).result, R::Wrong);
        QCOMPARE(run([&](auto d) { auth.login("second password!", "10.0.0.3", d); }).result, R::Ok);
        auth.logout(changed.token);
        QVERIFY(!auth.valid(changed.token));
    }

    // ── The whole dashboard, over HTTPS ──────────────────────────────────────
    void signInAndUseTheDashboard() {
        QTemporaryDir dir;
        GuardConfig cfg;
        cfg.dataDir = dir.path();
        cfg.dnsAddress = QHostAddress::LocalHost;
        cfg.dnsPort = 0;
        cfg.router = QStringLiteral("off");
        cfg.lists.clear();
        cfg.watchEnabled = false;
        cfg.dashboardAddress = QHostAddress::LocalHost;
        cfg.httpsPort = 0;
        cfg.httpPort = freePort();
        cfg.consoleFile = dir.filePath("console.txt");
        Guard guard(cfg);
        QVERIFY2(guard.start(), qPrintable(guard.errorString()));
        QVERIFY(guard.web());
        const quint16 port = guard.web()->httpsPort();
        QVERIFY(port);

        const QString console = QString::fromUtf8([&] { QFile f(cfg.consoleFile); f.open(QIODevice::ReadOnly); return f.readAll(); }());
        QFile codeFile(dir.filePath("setup-code.txt"));
        QVERIFY(codeFile.open(QIODevice::ReadOnly));
        const QString code = QString::fromLatin1(codeFile.readAll()).trimmed();
        QVERIFY(console.contains(code));
        QVERIFY(console.contains("Certificate fingerprint"));

        QNetworkAccessManager net;
        QString seenFingerprint;
        auto call = [&](const QByteArray& method, const QString& path, const QJsonObject& body = {},
                        bool header = true, const QString& scheme = QStringLiteral("https"), quint16 p = 0) {
            QNetworkRequest req(QUrl(QStringLiteral("%1://127.0.0.1:%2%3").arg(scheme).arg(p ? p : port).arg(path)));
            req.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
            if (method == "POST") {
                req.setHeader(QNetworkRequest::ContentTypeHeader, "application/json");
                if (header) req.setRawHeader("X-ShadowCypher", "1");
            }
            QNetworkReply* r = method == "POST" ? net.post(req, QJsonDocument(body).toJson()) : net.get(req);
            // The browser's check, done here: accept only the box's own certificate.
            connect(r, &QNetworkReply::sslErrors, r, [r, &seenFingerprint](const QList<QSslError>&) {
                const QSslCertificate c = r->sslConfiguration().peerCertificate();
                seenFingerprint = QString::fromLatin1(c.digest(QCryptographicHash::Sha256).toHex(':').toUpper());
                r->ignoreSslErrors();
            });
            QSignalSpy done(r, &QNetworkReply::finished);
            if (!r->isFinished()) done.wait(10000);
            Reply out;
            out.status = r->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
            out.body = r->readAll();
            out.json = QJsonDocument::fromJson(out.body).object();
            for (const auto& h : r->rawHeaderPairs()) out.headers.insert(h.first.toLower(), h.second);
            r->deleteLater();
            return out;
        };

        Reply s = call("GET", "/api/session");
        QCOMPARE(s.status, 200);
        QVERIFY(s.json["setup_needed"].toBool());
        QVERIFY(!s.json["signed_in"].toBool());
        QCOMPARE(seenFingerprint, s.json["fingerprint"].toString());
        QVERIFY(console.contains(seenFingerprint));

        QCOMPARE(call("GET", "/api/overview").status, 401);
        QCOMPARE(call("POST", "/api/setup", {{"code", code}, {"password", "a long password"}}, false).status, 403);
        QCOMPARE(call("POST", "/api/setup", {{"code", "ABCD-EFGH"}, {"password", "a long password"}}).status, 401);
        const Reply set = call("POST", "/api/setup", {{"code", code}, {"password", "a long password"}});
        QCOMPARE(set.status, 200);
        const QByteArray cookie = set.headers.value("set-cookie");
        QVERIFY(cookie.startsWith("sc_session="));
        QVERIFY(cookie.contains("HttpOnly") && cookie.contains("Secure") && cookie.contains("SameSite=Strict"));

        QVERIFY(call("GET", "/api/session").json["signed_in"].toBool());
        Reply o = call("GET", "/api/overview");
        QCOMPARE(o.status, 200);
        QVERIFY(o.json["dns"].toObject()["blocking"].toBool());
        QCOMPARE(o.headers.value("cache-control"), QByteArray("no-store"));

        QCOMPARE(call("POST", "/api/allow", {{"name", "Ads.Example.COM."}}).status, 200);
        QCOMPARE(call("POST", "/api/allow", {{"name", "not a name!"}}).status, 400);
        QCOMPARE(call("GET", "/api/overview").json["allow"].toArray(), QJsonArray{"ads.example.com"});
        QCOMPARE(call("POST", "/api/blocking", {{"enabled", false}, {"minutes", 10}}).status, 200);
        o = call("GET", "/api/overview");
        QVERIFY(!o.json["dns"].toObject()["blocking"].toBool());
        QVERIFY(o.json.contains("paused_until"));
        QCOMPARE(call("POST", "/api/blocking", {{"enabled", true}}).status, 200);
        QVERIFY(call("GET", "/api/overview").json["dns"].toObject()["blocking"].toBool());
        QCOMPARE(call("GET", "/api/incidents").json["incidents"].toArray().size(), 0);
        QCOMPARE(call("GET", "/api/devices").status, 200);
        QCOMPARE(call("GET", "/api/queries").status, 200);
        QCOMPARE(call("GET", "/api/nothing").status, 404);

        // What the owner changed is kept for the next start.
        QFile settings(dir.filePath("settings.json"));
        QVERIFY(settings.open(QIODevice::ReadOnly));
        QCOMPARE(QJsonDocument::fromJson(settings.readAll()).object()["allow"].toArray(), QJsonArray{"ads.example.com"});

        const Reply page = call("GET", "/");
        QCOMPARE(page.status, 200);
        QVERIFY(page.body.contains("<title>ShadowCypher Guard</title>"));
        QVERIFY(page.headers.value("content-security-policy").contains("script-src 'self'"));
        QCOMPARE(call("GET", "/app.js").status, 200);
        QCOMPARE(call("GET", "/../etc/passwd").status, 404);

        const Reply moved = call("GET", "/anything", {}, true, QStringLiteral("http"), cfg.httpPort);
        QCOMPARE(moved.status, 301);
        QCOMPARE(moved.headers.value("location"), QByteArray("https://127.0.0.1:") + QByteArray::number(port) + "/");

        QCOMPARE(call("POST", "/api/logout", {}).status, 200);
        QCOMPARE(call("GET", "/api/overview").status, 401);
        QCOMPARE(call("POST", "/api/login", {{"password", "a long password"}}).status, 200);
        QCOMPARE(call("GET", "/api/overview").status, 200);
    }
};

QTEST_GUILESS_MAIN(GuardTests)
#include "GuardTests.moc"
