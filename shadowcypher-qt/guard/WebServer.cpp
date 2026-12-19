#include "WebServer.h"
#include "Auth.h"
#include "Guard.h"
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QSslConfiguration>
#include <QSslServer>
#include <QSslSocket>
#include <QTcpServer>
#include <QTimer>

namespace {

const QByteArray kJson = "application/json; charset=utf-8";
const QByteArray kCookie = "sc_session";

QByteArray sessionCookie(const QByteArray& token, int maxAge) {
    return kCookie + '=' + token + "; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=" + QByteArray::number(maxAge);
}

QString resultText(DashboardAuth::Result r, int wait) {
    switch (r) {
    case DashboardAuth::Result::Ok: return {};
    case DashboardAuth::Result::Wrong: return QStringLiteral("Wrong password.");
    case DashboardAuth::Result::Locked:
        return QStringLiteral("Too many wrong tries from this device. Try again in %1.")
            .arg(wait >= 120 ? QStringLiteral("%1 minutes").arg((wait + 59) / 60) : QStringLiteral("%1 seconds").arg(wait));
    case DashboardAuth::Result::TooShort:
        return QStringLiteral("Use at least %1 characters.").arg(DashboardAuth::kMinLength);
    case DashboardAuth::Result::BadCode: return QStringLiteral("That setup code is not the one the box shows.");
    case DashboardAuth::Result::Busy: return QStringLiteral("Busy checking another password. Try again.");
    case DashboardAuth::Result::AlreadySet: return QStringLiteral("A password is already set. Sign in instead.");
    case DashboardAuth::Result::NotSet: return QStringLiteral("No password is set yet.");
    }
    return {};
}

int resultStatus(DashboardAuth::Result r) {
    switch (r) {
    case DashboardAuth::Result::Ok: return 200;
    case DashboardAuth::Result::Locked:
    case DashboardAuth::Result::Busy: return 429;
    case DashboardAuth::Result::AlreadySet:
    case DashboardAuth::Result::NotSet: return 409;
    case DashboardAuth::Result::TooShort: return 400;
    default: return 401;
    }
}

}  // namespace

WebServer::WebServer(Guard* guard, DashboardAuth* auth, TlsIdentity identity, QObject* parent)
    : QObject(parent), m_guard(guard), m_auth(auth), m_identity(std::move(identity)) {}

quint16 WebServer::httpsPort() const { return m_https ? m_https->serverPort() : 0; }

bool WebServer::listen(const QHostAddress& address, quint16 httpsPort, quint16 httpPort) {
    if (!QSslSocket::supportsSsl()) {
        m_error = QStringLiteral("this Qt has no TLS support");
        return false;
    }
    QSslConfiguration cfg = QSslConfiguration::defaultConfiguration();
    cfg.setLocalCertificate(m_identity.certificate);
    cfg.setPrivateKey(m_identity.key);
    cfg.setProtocol(QSsl::TlsV1_2OrLater);
    cfg.setPeerVerifyMode(QSslSocket::VerifyNone);
    m_https = new QSslServer(this);
    m_https->setSslConfiguration(cfg);
    m_https->setMaxPendingConnections(kMaxConnections);
    if (!m_https->listen(address, httpsPort)) {
        m_error = QStringLiteral("HTTPS port %1: %2").arg(httpsPort).arg(m_https->errorString());
        return false;
    }
    connect(m_https, &QSslServer::pendingConnectionAvailable, this, &WebServer::onHttps);
    // A failed handshake (the browser refusing the certificate, a port scan) just closes.
    connect(m_https, &QSslServer::errorOccurred, this, [](QSslSocket* s, QAbstractSocket::SocketError) {
        s->deleteLater();
    });
    if (httpPort) {
        m_http = new QTcpServer(this);
        if (m_http->listen(address, httpPort))
            connect(m_http, &QTcpServer::newConnection, this, &WebServer::onHttp);
        else
            qWarning("[web] port %u: %s (HTTPS still works)", httpPort, qPrintable(m_http->errorString()));
    }
    return true;
}

void WebServer::watch(QTcpSocket* sock, std::function<void(QTcpSocket*, const HttpRequest&)> handler) {
    if (m_open >= kMaxConnections) {
        sock->abort();
        sock->deleteLater();
        return;
    }
    ++m_open;
    connect(sock, &QObject::destroyed, this, [this]() { --m_open; });
    connect(sock, &QAbstractSocket::disconnected, sock, &QObject::deleteLater);
    QTimer::singleShot(kTimeoutMs, sock, [sock]() { sock->abort(); sock->deleteLater(); });
    auto readMore = [this, sock, handler]() {
        if (sock->property("handled").toBool()) return;
        QByteArray buf = sock->property("buf").toByteArray() + sock->readAll();
        const HttpParse p = parseHttpRequest(buf);
        switch (p.state) {
        case HttpParse::NeedMore:
            sock->setProperty("buf", buf);
            return;
        case HttpParse::Bad:
            sock->setProperty("handled", true);
            reply(sock, 400, "text/plain", "Bad request\n");
            return;
        case HttpParse::TooLarge:
            sock->setProperty("handled", true);
            reply(sock, 413, "text/plain", "Too large\n");
            return;
        case HttpParse::Done:
            sock->setProperty("handled", true);
            sock->setProperty("buf", QByteArray());
            handler(sock, p.request);
            return;
        }
    };
    connect(sock, &QIODevice::readyRead, this, readMore);
    if (sock->bytesAvailable()) readMore();
}

void WebServer::onHttps() {
    while (m_https->hasPendingConnections())
        if (QTcpSocket* s = m_https->nextPendingConnection())
            watch(s, [this](QTcpSocket* sock, const HttpRequest& req) { serve(sock, req); });
}

void WebServer::onHttp() {
    while (QTcpSocket* s = m_http->nextPendingConnection()) {
        watch(s, [this](QTcpSocket* sock, const HttpRequest& req) {
            // Plain HTTP only points to HTTPS, on the name or address that was asked for.
            QByteArray host = req.header("host");
            const int colon = host.lastIndexOf(':');
            if (colon > 0 && !host.endsWith(']')) host.truncate(colon);
            if (host.isEmpty()) host = sock->localAddress().toString().toLatin1();
            const quint16 port = httpsPort();
            const QByteArray location = "https://" + host + (port == 443 ? QByteArray() : ':' + QByteArray::number(port)) + '/';
            reply(sock, 301, "text/plain", "See " + location + "\n", {{"Location", location}});
        });
    }
}

void WebServer::reply(QTcpSocket* sock, int status, const QByteArray& type, const QByteArray& body,
                      const QList<QPair<QByteArray, QByteArray>>& headers) {
    if (!sock || sock->state() != QAbstractSocket::ConnectedState) return;
    sock->write(httpResponse(status, type, body, headers));
    sock->disconnectFromHost();
}

void WebServer::json(QTcpSocket* sock, int status, const QJsonObject& body,
                     const QList<QPair<QByteArray, QByteArray>>& headers) {
    auto h = headers;
    h.append(qMakePair(QByteArray("Cache-Control"), QByteArray("no-store")));
    reply(sock, status, kJson, QJsonDocument(body).toJson(QJsonDocument::Compact), h);
}

void WebServer::serve(QTcpSocket* sock, const HttpRequest& req) {
    if (req.path.startsWith(QStringLiteral("/api/"))) return api(sock, req);
    if (req.method != "GET" && req.method != "HEAD") return reply(sock, 405, "text/plain", "Method not allowed\n");
    static const QHash<QString, QPair<QString, QByteArray>> files = {
        {QStringLiteral("/"), {QStringLiteral(":/web/index.html"), "text/html; charset=utf-8"}},
        {QStringLiteral("/index.html"), {QStringLiteral(":/web/index.html"), "text/html; charset=utf-8"}},
        {QStringLiteral("/app.js"), {QStringLiteral(":/web/app.js"), "text/javascript; charset=utf-8"}},
        {QStringLiteral("/style.css"), {QStringLiteral(":/web/style.css"), "text/css; charset=utf-8"}},
        {QStringLiteral("/icon.svg"), {QStringLiteral(":/web/icon.svg"), "image/svg+xml"}},
    };
    const auto it = files.constFind(req.path);
    if (it == files.constEnd()) return reply(sock, 404, "text/plain", "Not found\n");
    QFile f(it->first);
    if (!f.open(QIODevice::ReadOnly)) return reply(sock, 404, "text/plain", "Not found\n");
    const QByteArray body = f.readAll();
    if (req.method == "HEAD") {
        QByteArray head = httpResponse(200, it->second, body);
        head.truncate(head.indexOf("\r\n\r\n") + 4);
        sock->write(head);
        sock->disconnectFromHost();
        return;
    }
    reply(sock, 200, it->second, body, {{"Cache-Control", "no-cache"}});
}

void WebServer::api(QTcpSocket* sock, const HttpRequest& req) {
    const QString path = req.path;
    const QString client = sock->peerAddress().toString();
    const QByteArray token = req.cookie(kCookie);
    const bool post = req.method == "POST";
    if (!post && req.method != "GET") return json(sock, 405, {{QStringLiteral("error"), QStringLiteral("method not allowed")}});
    QJsonObject body;
    if (post) {
        // Only this page's own scripts can send these; a form on another site cannot.
        if (req.header("x-shadowcypher") != "1" || !req.header("content-type").startsWith("application/json"))
            return json(sock, 403, {{QStringLiteral("error"), QStringLiteral("refused")}});
        QJsonParseError err;
        const QJsonDocument doc = QJsonDocument::fromJson(req.body.isEmpty() ? QByteArray("{}") : req.body, &err);
        if (err.error != QJsonParseError::NoError || !doc.isObject())
            return json(sock, 400, {{QStringLiteral("error"), QStringLiteral("expected a JSON object")}});
        body = doc.object();
    }
    QPointer<QTcpSocket> guard(sock);
    auto authDone = [this, guard](DashboardAuth::Result r, const QByteArray& newToken, int wait) {
        if (!guard) return;
        if (r != DashboardAuth::Result::Ok)
            return json(guard, resultStatus(r), {{QStringLiteral("error"), resultText(r, wait)}});
        json(guard, 200, {{QStringLiteral("ok"), true}},
             {{"Set-Cookie", sessionCookie(newToken, int(DashboardAuth::kSessionMs / 1000))}});
    };

    // ── Open to anyone on the network ────────────────────────────────────────
    if (path == QStringLiteral("/api/session") && !post)
        return json(sock, 200, {{QStringLiteral("signed_in"), m_auth->valid(token)},
                                {QStringLiteral("setup_needed"), !m_auth->hasPassword()},
                                {QStringLiteral("fingerprint"), m_identity.fingerprint}});
    if (path == QStringLiteral("/api/setup") && post)
        return m_auth->setup(body.value(QStringLiteral("code")).toString(),
                             body.value(QStringLiteral("password")).toString(), client, authDone);
    if (path == QStringLiteral("/api/login") && post)
        return m_auth->login(body.value(QStringLiteral("password")).toString(), client, authDone);
    if (path == QStringLiteral("/api/logout") && post) {
        m_auth->logout(token);
        return json(sock, 200, {{QStringLiteral("ok"), true}}, {{"Set-Cookie", sessionCookie("", 0)}});
    }

    // ── The owner only ───────────────────────────────────────────────────────
    if (!m_auth->valid(token)) return json(sock, 401, {{QStringLiteral("error"), QStringLiteral("sign in first")}});

    if (path == QStringLiteral("/api/password") && post)
        return m_auth->changePassword(token, body.value(QStringLiteral("current")).toString(),
                                      body.value(QStringLiteral("next")).toString(), authDone);
    if (path == QStringLiteral("/api/overview") && !post) {
        QJsonObject o = m_guard->status();
        QJsonObject dns = o.value(QStringLiteral("dns")).toObject();
        dns.remove(QStringLiteral("clients"));
        o[QStringLiteral("dns")] = dns;
        o[QStringLiteral("fingerprint")] = m_identity.fingerprint;
        return json(sock, 200, o);
    }
    if (path == QStringLiteral("/api/incidents") && !post)
        return json(sock, 200, {{QStringLiteral("incidents"), m_guard->incidents()->all()}});
    if (path == QStringLiteral("/api/incidents/ack") && post) {
        if (body.value(QStringLiteral("all")).toBool())
            return json(sock, 200, {{QStringLiteral("acknowledged"), m_guard->incidents()->acknowledgeAll()}});
        const bool ok = m_guard->incidents()->acknowledge(body.value(QStringLiteral("id")).toInt());
        return json(sock, ok ? 200 : 404, {{QStringLiteral("ok"), ok}});
    }
    if (path == QStringLiteral("/api/devices") && !post)
        return json(sock, 200, {{QStringLiteral("devices"), m_guard->devices()}});
    if (path == QStringLiteral("/api/queries") && !post)
        return json(sock, 200, {{QStringLiteral("queries"), m_guard->dns()->recent()}});
    if (path == QStringLiteral("/api/blocking") && post) {
        m_guard->setBlocking(body.value(QStringLiteral("enabled")).toBool(true),
                             std::clamp(body.value(QStringLiteral("minutes")).toInt(0), 0, 24 * 60));
        return json(sock, 200, {{QStringLiteral("ok"), true}});
    }
    if (path == QStringLiteral("/api/allow") && post) {
        const bool ok = m_guard->allow(body.value(QStringLiteral("name")).toString());
        return json(sock, ok ? 200 : 400, ok ? QJsonObject{{QStringLiteral("ok"), true}}
                                             : QJsonObject{{QStringLiteral("error"), QStringLiteral("not a valid name")}});
    }
    if (path == QStringLiteral("/api/allow/remove") && post) {
        const bool ok = m_guard->unallow(body.value(QStringLiteral("name")).toString());
        return json(sock, ok ? 200 : 404, {{QStringLiteral("ok"), ok}});
    }
    if (path == QStringLiteral("/api/lists/update") && post) {
        m_guard->updateLists();
        return json(sock, 200, {{QStringLiteral("ok"), true}});
    }
    json(sock, 404, {{QStringLiteral("error"), QStringLiteral("no such endpoint")}});
}
