#include "DnsFilter.h"
#include <QNetworkAccessManager>
#include <QNetworkDatagram>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QPointer>
#include <QRandomGenerator>
#include <QSet>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTimer>
#include <QUdpSocket>
#include <algorithm>
#include <memory>

namespace shadow {
namespace {

const QByteArray kDnsMessage = "application/dns-message";

// Probes that ask "may I use my own encrypted DNS here?". Answering "no such
// name" keeps the device on this box's DNS, where blocking works:
//  - Firefox turns its automatic DNS over HTTPS off (support.mozilla.org, "canary domain");
//  - Apple devices turn iCloud Private Relay off for this network
//    (developer.apple.com, "Prepare your network for iCloud Private Relay").
bool isCanary(const QByteArray& name) {
    return name == "use-application-dns.net" || name == "mask.icloud.com" || name == "mask-h2.icloud.com";
}

bool isPrivateReverse(const QByteArray& name) {
    if (name.endsWith(".in-addr.arpa")) {
        const QList<QByteArray> labels = name.left(name.size() - 13).split('.');
        if (labels.isEmpty()) return false;
        bool ok1 = false, ok2 = false;
        const int a = labels.last().toInt(&ok1);
        const int b = labels.size() >= 2 ? labels[labels.size() - 2].toInt(&ok2) : -1;
        if (!ok1) return false;
        if (a == 10 || a == 127) return true;
        if (!ok2) return false;
        return (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31) || (a == 169 && b == 254);
    }
    if (name.endsWith(".ip6.arpa")) {
        // Nibbles are written last first: fd00::/8 ends "d.f.ip6.arpa".
        for (const char* zone : {"c.f.ip6.arpa", "d.f.ip6.arpa", "8.e.f.ip6.arpa", "9.e.f.ip6.arpa",
                                 "a.e.f.ip6.arpa", "b.e.f.ip6.arpa"})
            if (name.endsWith(QByteArray(".") + zone)) return true;
    }
    return false;
}

QString iso(qint64 ms) {
    return QDateTime::fromMSecsSinceEpoch(ms).toUTC().toString(Qt::ISODate);
}

QString typeName(quint16 type) {
    switch (type) {
    case dns::A: return QStringLiteral("A");
    case dns::AAAA: return QStringLiteral("AAAA");
    case dns::CNAME: return QStringLiteral("CNAME");
    case dns::MX: return QStringLiteral("MX");
    case dns::TXT: return QStringLiteral("TXT");
    case dns::PTR: return QStringLiteral("PTR");
    case dns::SRV: return QStringLiteral("SRV");
    case dns::NS: return QStringLiteral("NS");
    case dns::SOA: return QStringLiteral("SOA");
    case dns::SVCB: return QStringLiteral("SVCB");
    case dns::HTTPS: return QStringLiteral("HTTPS");
    case dns::ANY: return QStringLiteral("ANY");
    default: return QString::number(type);
    }
}

}  // namespace

// ── DNS over HTTPS ────────────────────────────────────────────────────────────

DohUpstream::DohUpstream(QList<QUrl> resolvers, int timeoutMs, QObject* parent)
    : QObject(parent), m_net(new QNetworkAccessManager(this)),
      m_resolvers(std::move(resolvers)), m_timeoutMs(timeoutMs) {}

QString DohUpstream::describe() const {
    QStringList hosts;
    for (const QUrl& u : m_resolvers) hosts.append(u.host());
    return QStringLiteral("DNS over HTTPS (") + hosts.join(QStringLiteral(", ")) + QLatin1Char(')');
}

void DohUpstream::resolve(const QByteArray& query, Done done) {
    attempt(query, 0, std::move(done), {});
}

void DohUpstream::attempt(QByteArray query, int index, Done done, QString errors) {
    if (index >= m_resolvers.size()) {
        done({}, errors.isEmpty() ? QStringLiteral("no resolver set") : errors);
        return;
    }
    QNetworkRequest req(m_resolvers[index]);
    req.setHeader(QNetworkRequest::ContentTypeHeader, kDnsMessage);
    req.setRawHeader("Accept", kDnsMessage);
    req.setTransferTimeout(m_timeoutMs);
    // Never follow a redirect: a resolver URL that moves is not the one chosen.
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
    QNetworkReply* reply = m_net->post(req, query);
    connect(reply, &QNetworkReply::finished, this, [this, reply, query, index, done, errors]() mutable {
        reply->deleteLater();
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray type = reply->header(QNetworkRequest::ContentTypeHeader).toByteArray();
        const QByteArray body = reply->readAll();
        QString why;
        if (status != 0 && status != 200) why = QStringLiteral("HTTP ") + QString::number(status);
        else if (reply->error() != QNetworkReply::NoError) why = reply->errorString();
        else if (!type.startsWith(kDnsMessage)) why = QStringLiteral("not a DNS answer");
        else if (body.size() < 12) why = QStringLiteral("answer too short");
        if (why.isEmpty()) {
            done(body, {});
            return;
        }
        if (!errors.isEmpty()) errors += QStringLiteral("; ");
        errors += m_resolvers[index].host() + QStringLiteral(": ") + why;
        attempt(query, index + 1, done, errors);
    });
}

// ── Plain UDP, for the home network's own names ──────────────────────────────

UdpUpstream::UdpUpstream(QHostAddress server, quint16 port, int timeoutMs, QObject* parent)
    : QObject(parent), m_server(std::move(server)), m_port(port), m_timeoutMs(timeoutMs) {}

QString UdpUpstream::describe() const {
    return QStringLiteral("router at ") + m_server.toString();
}

void UdpUpstream::resolve(const QByteArray& query, Done done) {
    auto* sock = new QUdpSocket(this);
    auto finished = std::make_shared<bool>(false);
    const quint16 id = static_cast<quint16>(QRandomGenerator::system()->generate());
    QByteArray out = query;
    dns::setId(out, id);
    auto complete = [sock, finished, done](const QByteArray& reply, const QString& error) {
        if (*finished) return;
        *finished = true;
        sock->deleteLater();
        done(reply, error);
    };
    connect(sock, &QUdpSocket::readyRead, this, [this, sock, id, complete]() {
        while (sock->hasPendingDatagrams()) {
            const QNetworkDatagram d = sock->receiveDatagram();
            // Only the server asked, only the ID sent: anything else is ignored.
            if (d.senderAddress().isEqual(m_server, QHostAddress::ConvertV4MappedToIPv4) &&
                d.senderPort() == m_port && d.data().size() >= 12 &&
                static_cast<quint8>(d.data()[0]) == (id >> 8) &&
                static_cast<quint8>(d.data()[1]) == (id & 0xff)) {
                complete(d.data(), {});
                return;
            }
        }
    });
    QTimer::singleShot(m_timeoutMs, sock, [complete, this]() {
        complete({}, m_server.toString() + QStringLiteral(" did not answer"));
    });
    if (sock->writeDatagram(out, m_server, m_port) < 0)
        complete({}, sock->errorString());
}

// ── The filter ────────────────────────────────────────────────────────────────

DnsFilter::DnsFilter(const Blocklist* blocklist, DnsUpstream* upstream, QObject* parent, Clock clock)
    : QObject(parent), m_blocklist(blocklist), m_upstream(upstream), m_clock(std::move(clock)) {
    m_startedMs = now();
}

bool DnsFilter::isLocalClient(const QHostAddress& address) {
    bool mapped = false;
    const quint32 v4 = address.toIPv4Address(&mapped);
    if (mapped) {
        const quint8 a = v4 >> 24, b = (v4 >> 16) & 0xff;
        return a == 10 || a == 127 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) ||
               (a == 169 && b == 254) || (a == 100 && b >= 64 && b <= 127);  // last: carrier-grade NAT, VPN meshes
    }
    if (address.protocol() != QAbstractSocket::IPv6Protocol) return false;
    const Q_IPV6ADDR v6 = address.toIPv6Address();
    return address.isLoopback() || (v6[0] & 0xfe) == 0xfc ||           // fc00::/7, unique local
           (v6[0] == 0xfe && (v6[1] & 0xc0) == 0x80);                   // fe80::/10, link local
}

bool DnsFilter::isHomeName(const QByteArray& name) {
    if (name.isEmpty()) return false;
    if (!name.contains('.')) return true;
    for (const char* zone : {"local", "lan", "home", "home.arpa", "internal", "localdomain"}) {
        const QByteArray z(zone);
        if (name == z || name.endsWith('.' + z)) return true;
    }
    return isPrivateReverse(name);
}

bool DnsFilter::listen(const QHostAddress& address, quint16 port) {
    delete m_udp;
    delete m_tcp;
    m_udp = new QUdpSocket(this);
    m_tcp = new QTcpServer(this);
    if (!m_udp->bind(address, port)) {
        m_error = QStringLiteral("UDP: ") + m_udp->errorString();
        return false;
    }
    m_port = m_udp->localPort();
    if (!m_tcp->listen(address, m_port)) {
        m_error = QStringLiteral("TCP: ") + m_tcp->errorString();
        return false;
    }
    m_tcp->setMaxPendingConnections(64);
    connect(m_udp, &QUdpSocket::readyRead, this, &DnsFilter::onUdp);
    connect(m_tcp, &QTcpServer::newConnection, this, &DnsFilter::onTcp);
    return true;
}

void DnsFilter::onUdp() {
    while (m_udp->hasPendingDatagrams()) {
        const QNetworkDatagram d = m_udp->receiveDatagram(4096);
        if (!d.isValid()) continue;
        QPointer<QUdpSocket> sock = m_udp;
        const QHostAddress to = d.senderAddress();
        const quint16 toPort = d.senderPort();
        handle(d.data(), to, false, [sock, to, toPort](const QByteArray& reply) {
            if (sock && !reply.isEmpty()) sock->writeDatagram(reply, to, toPort);
        });
    }
}

void DnsFilter::onTcp() {
    while (QTcpSocket* sock = m_tcp->nextPendingConnection()) {
        // RFC 7766: two-byte length, then the message; several may follow on one connection.
        auto* idle = new QTimer(sock);
        idle->setSingleShot(true);
        idle->start(10000);
        connect(idle, &QTimer::timeout, sock, &QTcpSocket::abort);
        connect(sock, &QTcpSocket::disconnected, sock, &QObject::deleteLater);
        connect(sock, &QTcpSocket::readyRead, this, [this, sock, idle]() {
            idle->start(10000);
            QByteArray buf = sock->property("dnsbuf").toByteArray() + sock->readAll();
            while (buf.size() >= 2) {
                const int len = (static_cast<quint8>(buf[0]) << 8) | static_cast<quint8>(buf[1]);
                if (len == 0) { sock->abort(); return; }
                if (buf.size() < 2 + len) break;
                const QByteArray msg = buf.mid(2, len);
                buf.remove(0, 2 + len);
                QPointer<QTcpSocket> guard = sock;
                handle(msg, sock->peerAddress(), true, [guard](const QByteArray& reply) {
                    if (!guard || reply.isEmpty() || reply.size() > 65535) return;
                    QByteArray framed;
                    framed.append(static_cast<char>(reply.size() >> 8));
                    framed.append(static_cast<char>(reply.size() & 0xff));
                    guard->write(framed + reply);
                });
            }
            if (sock->state() == QAbstractSocket::ConnectedState) sock->setProperty("dnsbuf", buf);
        });
    }
}

void DnsFilter::handle(const QByteArray& wire, const QHostAddress& client, bool overTcp,
                       std::function<void(const QByteArray&)> reply) {
    bool v4 = false;
    const quint32 v4Address = client.toIPv4Address(&v4);
    const QString who = v4 ? QHostAddress(v4Address).toString() : client.toString();
    const auto parsed = dns::parseQuery(wire);
    if (!parsed) {
        reply(dns::formatErrorFor(wire));
        return;
    }
    const dns::Query& q = *parsed;
    const int maxSize = overTcp ? 65535 : q.udpSize;
    auto send = [&reply, maxSize](const QByteArray& r) { reply(dns::truncatedFor(r, maxSize)); };

    if (!isLocalClient(client)) {
        note(who, q.name, q.type, Outcome::Refused);
        send(dns::errorResponse(q, dns::Refused));
        return;
    }
    if (q.name == "localhost" || q.name.endsWith(".localhost")) {
        note(who, q.name, q.type, Outcome::Local);
        send(dns::errorResponse(q, dns::NxDomain));
        return;
    }
    if (m_blocking && isCanary(q.name)) {
        note(who, q.name, q.type, Outcome::Blocked, QStringLiteral("keeps the device on this DNS"));
        send(dns::errorResponse(q, dns::NxDomain));
        return;
    }
    if (isHomeName(q.name)) {
        if (!m_local) {
            note(who, q.name, q.type, Outcome::Local);
            send(dns::errorResponse(q, dns::NxDomain));
            return;
        }
        QByteArray out = q.wire;
        dns::setId(out, 0);
        QPointer<DnsFilter> self(this);
        m_local->resolve(out, [self, q, who, maxSize, reply](const QByteArray& r, const QString&) {
            if (!self) return;
            const bool ok = !r.isEmpty() && dns::answersQuestion(r, q.name, q.type);
            self->note(who, q.name, q.type, ok ? Outcome::Local : Outcome::Failed);
            if (!ok) {
                reply(dns::truncatedFor(dns::errorResponse(q, dns::ServFail), maxSize));
                return;
            }
            QByteArray answer = r;
            dns::setId(answer, q.id);
            reply(dns::truncatedFor(answer, maxSize));
        });
        return;
    }
    QString source;
    if (m_blocking && m_blocklist && m_blocklist->blocked(q.name, &source)) {
        note(who, q.name, q.type, Outcome::Blocked, source);
        send(dns::blockedResponse(q));
        return;
    }

    const QByteArray key = cacheKey(q);
    const auto hit = m_cache.constFind(key);
    if (hit != m_cache.constEnd()) {
        const qint64 age = (now() - hit->storedMs) / 1000;
        if (age < hit->ttl) {
            const QByteArray cached = hit->response;
            QString aliasSource;
            if (m_blocking && blockedAlias(cached, &aliasSource)) {
                note(who, q.name, q.type, Outcome::Blocked, aliasSource);
                send(dns::blockedResponse(q));
                return;
            }
            note(who, q.name, q.type, Outcome::Cached);
            send(dns::withAgedTtls(cached, static_cast<quint32>(age), q.id));
            return;
        }
        m_cache.remove(key);
    }
    forward(q, who, maxSize, std::move(reply));
}

void DnsFilter::forward(const dns::Query& q, const QString& client, int maxSize,
                        std::function<void(const QByteArray&)> reply) {
    const QByteArray key = cacheKey(q);
    auto it = m_pending.find(key);
    if (it != m_pending.end()) {
        // Already being looked up for someone else: wait for that answer.
        if (m_pendingCount >= kPendingMax) {
            note(client, q.name, q.type, Outcome::Failed);
            reply(dns::truncatedFor(dns::errorResponse(q, dns::ServFail), maxSize));
            return;
        }
        it->append(Waiter{q, maxSize, client, std::move(reply)});
        ++m_pendingCount;
        return;
    }
    if (m_pendingCount >= kPendingMax || !m_upstream) {
        note(client, q.name, q.type, Outcome::Failed);
        reply(dns::truncatedFor(dns::errorResponse(q, dns::ServFail), maxSize));
        return;
    }
    m_pending.insert(key, {Waiter{q, maxSize, client, std::move(reply)}});
    ++m_pendingCount;

    // RFC 8484 4.1: ID 0, so the same question is the same request.
    QByteArray out = q.wire;
    dns::setId(out, 0);
    QPointer<DnsFilter> self(this);
    m_upstream->resolve(out, [self, key](const QByteArray& r, const QString& error) {
        if (self) self->finish(key, r, error);
    });
}

void DnsFilter::finish(const QByteArray& key, const QByteArray& response, const QString& error) {
    const QList<Waiter> waiters = m_pending.take(key);
    m_pendingCount -= static_cast<int>(waiters.size());
    if (waiters.isEmpty()) return;
    const dns::Query& first = waiters.first().query;
    const int rcode = dns::rcodeOf(response);
    const bool usable = error.isEmpty() && rcode >= 0 && dns::answersQuestion(response, first.name, first.type);
    if (!usable) {
        if (!error.isEmpty()) qWarning("[dns] %s: %s", first.name.constData(), qPrintable(error));
        for (const Waiter& w : waiters) {
            note(w.client, w.query.name, w.query.type, Outcome::Failed);
            w.reply(dns::truncatedFor(dns::errorResponse(w.query, dns::ServFail), w.maxSize));
        }
        return;
    }

    if (rcode == dns::NoError || rcode == dns::NxDomain) {
        if (const auto ttl = dns::minimumTtl(response); ttl && *ttl > 0) {
            QByteArray stored = response;
            dns::setId(stored, 0);
            if (!m_cache.contains(key)) m_cacheOrder.enqueue(key);
            m_cache.insert(key, CacheEntry{stored, now(), std::min(*ttl, kTtlCap)});
            while (m_cache.size() > kCacheMax && !m_cacheOrder.isEmpty())
                m_cache.remove(m_cacheOrder.dequeue());
            // The order queue also holds keys already removed on expiry; keep it bounded.
            if (m_cacheOrder.size() > 2 * kCacheMax) {
                QQueue<QByteArray> kept;
                QSet<QByteArray> seen;
                for (const QByteArray& k : std::as_const(m_cacheOrder))
                    if (m_cache.contains(k) && !seen.contains(k)) {
                        seen.insert(k);
                        kept.enqueue(k);
                    }
                m_cacheOrder = kept;
            }
        }
    }

    QString aliasSource;
    const bool alias = m_blocking && blockedAlias(response, &aliasSource);
    for (const Waiter& w : waiters) {
        if (alias) {
            note(w.client, w.query.name, w.query.type, Outcome::Blocked, aliasSource);
            w.reply(dns::truncatedFor(dns::blockedResponse(w.query), w.maxSize));
            continue;
        }
        QByteArray answer = response;
        dns::setId(answer, w.query.id);
        note(w.client, w.query.name, w.query.type, Outcome::Forwarded);
        w.reply(dns::truncatedFor(answer, w.maxSize));
    }
}

std::optional<QByteArray> DnsFilter::blockedAlias(const QByteArray& response, QString* source) const {
    if (!m_blocklist) return std::nullopt;
    for (const QByteArray& target : dns::cnameTargets(response)) {
        QString list;
        if (m_blocklist->blocked(target, &list)) {
            if (source) *source = QStringLiteral("alias of ") + QString::fromLatin1(target) +
                                  QStringLiteral(" (") + list + QLatin1Char(')');
            return target;
        }
    }
    return std::nullopt;
}

QByteArray DnsFilter::cacheKey(const dns::Query& q) {
    QByteArray key = q.name;
    key.append('\0');
    key.append(QByteArray::number(q.type)).append('/').append(QByteArray::number(q.qclass));
    // A reply to a query with EDNS carries an OPT record; one with CD set may
    // hold data that failed DNSSEC checks. Neither is served to a query without.
    key.append(q.edns ? "/e" : "/-").append((q.flags & 0x0010) ? "c" : "-");
    return key;
}

void DnsFilter::note(const QString& client, const QByteArray& name, quint16 type, Outcome outcome,
                     const QString& source) {
    const qint64 t = now();
    ++m_total;
    ClientStats& c = m_clients[client];
    ++c.queries;
    c.lastSeenMs = t;
    switch (outcome) {
    case Outcome::Blocked:
        ++m_blocked;
        ++c.blocked;
        ++m_topBlocked[name];
        if (m_topBlocked.size() > kTopMax) {
            // Keep the names blocked more than once; the long tail goes.
            for (auto it = m_topBlocked.begin(); it != m_topBlocked.end();)
                it = it.value() <= 1 ? m_topBlocked.erase(it) : std::next(it);
        }
        break;
    case Outcome::Cached:    ++m_cached; break;
    case Outcome::Forwarded: ++m_forwarded; break;
    case Outcome::Failed:    ++m_failed; break;
    case Outcome::Refused:   ++m_refused; break;
    case Outcome::Local:     break;
    }
    m_recent.enqueue(Entry{t, client, name, type, outcome, source});
    while (m_recent.size() > kRecentMax) m_recent.dequeue();
}

QJsonObject DnsFilter::stats() const {
    QJsonObject o;
    o[QStringLiteral("blocking")]    = m_blocking;
    o[QStringLiteral("queries")]     = m_total;
    o[QStringLiteral("blocked")]     = m_blocked;
    o[QStringLiteral("cached")]      = m_cached;
    o[QStringLiteral("forwarded")]   = m_forwarded;
    o[QStringLiteral("failed")]      = m_failed;
    o[QStringLiteral("refused")]     = m_refused;
    o[QStringLiteral("cache_size")]  = static_cast<int>(m_cache.size());
    o[QStringLiteral("list_size")]   = m_blocklist ? m_blocklist->size() : 0;
    o[QStringLiteral("since")]       = iso(m_startedMs);
    o[QStringLiteral("upstream")]    = m_upstream ? m_upstream->describe() : QString();
    o[QStringLiteral("home_names")]  = m_local ? m_local->describe() : QStringLiteral("not looked up");

    QList<QPair<QByteArray, qint64>> top;
    for (auto it = m_topBlocked.cbegin(); it != m_topBlocked.cend(); ++it) top.append({it.key(), it.value()});
    std::sort(top.begin(), top.end(), [](const auto& a, const auto& b) {
        return a.second != b.second ? a.second > b.second : a.first < b.first;
    });
    QJsonArray topArr;
    for (int i = 0; i < top.size() && i < 25; ++i)
        topArr.append(QJsonObject{{QStringLiteral("name"), QString::fromLatin1(top[i].first)},
                                  {QStringLiteral("count"), top[i].second}});
    o[QStringLiteral("top_blocked")] = topArr;

    QJsonArray clients;
    for (auto it = m_clients.cbegin(); it != m_clients.cend(); ++it)
        clients.append(QJsonObject{
            {QStringLiteral("address"), it.key()},
            {QStringLiteral("queries"), it->queries},
            {QStringLiteral("blocked"), it->blocked},
            {QStringLiteral("last_seen"), iso(it->lastSeenMs)}});
    o[QStringLiteral("clients")] = clients;
    return o;
}

QJsonArray DnsFilter::recent() const {
    QJsonArray out;
    for (auto it = m_recent.crbegin(); it != m_recent.crend(); ++it) {
        const char* what = "forwarded";
        switch (it->outcome) {
        case Outcome::Blocked: what = "blocked"; break;
        case Outcome::Cached: what = "cached"; break;
        case Outcome::Forwarded: what = "forwarded"; break;
        case Outcome::Local: what = "home"; break;
        case Outcome::Refused: what = "refused"; break;
        case Outcome::Failed: what = "failed"; break;
        }
        QJsonObject e{{QStringLiteral("at"), iso(it->atMs)},
                      {QStringLiteral("client"), it->client},
                      {QStringLiteral("name"), QString::fromLatin1(it->name)},
                      {QStringLiteral("type"), typeName(it->type)},
                      {QStringLiteral("result"), QString::fromLatin1(what)}};
        if (!it->source.isEmpty()) e[QStringLiteral("reason")] = it->source;
        out.append(e);
    }
    return out;
}

void DnsFilter::clearCache() {
    m_cache.clear();
    m_cacheOrder.clear();
}

}  // namespace shadow
