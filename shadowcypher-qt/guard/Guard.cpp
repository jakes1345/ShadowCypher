#include "Guard.h"
#include "Auth.h"
#include "LanInfo.h"
#include "Tls.h"
#include "WebServer.h"
#include <QHostInfo>
#include <QNetworkInterface>
#include <QDateTime>
#include <QDir>
#include <QFileInfo>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QSaveFile>
#include <QSet>
#include <QSettings>

namespace {

QStringList listValue(const QSettings& s, const QString& key) {
    // QSettings reads "a, b" as a list already; a single value comes back as a string.
    const QVariant v = s.value(key);
    QStringList out;
    for (const QString& part : v.toStringList())
        for (const QString& item : part.split(QLatin1Char(','), Qt::SkipEmptyParts))
            if (!item.trimmed().isEmpty()) out.append(item.trimmed());
    return out;
}

}  // namespace

GuardConfig GuardConfig::load(const QString& path, QString* error) {
    GuardConfig c;
    c.upstreams = {QUrl(QStringLiteral("https://dns.quad9.net/dns-query")),
                   QUrl(QStringLiteral("https://cloudflare-dns.com/dns-query"))};
    c.router = QStringLiteral("auto");
    c.lists = {{QStringLiteral("StevenBlack hosts (ads, trackers, malware)"),
                QUrl(QStringLiteral("https://raw.githubusercontent.com/StevenBlack/hosts/master/hosts"))}};
    if (path.isEmpty() || !QFileInfo::exists(path)) return c;

    QSettings s(path, QSettings::IniFormat);
    if (s.status() != QSettings::NoError) {
        if (error) *error = QStringLiteral("cannot read ") + path;
        return c;
    }
    // Qt reads keys under [General] as top-level ones.
    c.dataDir = s.value(QStringLiteral("data_dir"), c.dataDir).toString();

    s.beginGroup(QStringLiteral("dns"));
    if (s.contains(QStringLiteral("listen"))) c.dnsAddress = QHostAddress(s.value(QStringLiteral("listen")).toString());
    c.dnsPort  = static_cast<quint16>(s.value(QStringLiteral("port"), c.dnsPort).toUInt());
    c.blocking = s.value(QStringLiteral("blocking"), c.blocking).toBool();
    c.router   = s.value(QStringLiteral("router"), c.router).toString().trimmed();
    if (s.contains(QStringLiteral("upstream"))) {
        QList<QUrl> ups;
        for (const QString& u : listValue(s, QStringLiteral("upstream"))) {
            const QUrl url(u);
            // Only HTTPS: the point of the upstream is that nobody on the way reads it.
            if (url.isValid() && url.scheme() == QStringLiteral("https")) ups.append(url);
            else if (error) *error = QStringLiteral("ignored upstream that is not https: ") + u;
        }
        if (!ups.isEmpty()) c.upstreams = ups;
    }
    s.endGroup();

    // [lists]: one line per list, "name = url". An empty section means no lists.
    if (s.childGroups().contains(QStringLiteral("lists"))) {
        c.lists.clear();
        s.beginGroup(QStringLiteral("lists"));
        for (const QString& key : s.childKeys()) {
            if (key == QStringLiteral("update_hours")) {
                c.listUpdateHours = std::max(1, s.value(key).toInt());
                continue;
            }
            const QUrl url(s.value(key).toString().trimmed());
            if (url.isValid() && (url.scheme() == QStringLiteral("https") || url.isLocalFile()))
                c.lists.append({QString(key).replace(QLatin1Char('_'), QLatin1Char(' ')), url});
        }
        s.endGroup();
    }
    c.allowed = listValue(s, QStringLiteral("allow/names"));

    s.beginGroup(QStringLiteral("dashboard"));
    c.dashboard = s.value(QStringLiteral("enabled"), c.dashboard).toBool();
    if (s.contains(QStringLiteral("listen"))) c.dashboardAddress = QHostAddress(s.value(QStringLiteral("listen")).toString());
    c.httpsPort = static_cast<quint16>(s.value(QStringLiteral("port"), c.httpsPort).toUInt());
    c.httpPort = static_cast<quint16>(s.value(QStringLiteral("http_port"), c.httpPort).toUInt());
    c.setupCodeFile = s.value(QStringLiteral("setup_code_file")).toString();
    c.consoleFile = s.value(QStringLiteral("console_file")).toString();
    s.endGroup();

    s.beginGroup(QStringLiteral("watch"));
    c.watchEnabled           = s.value(QStringLiteral("enabled"), c.watchEnabled).toBool();
    c.watch.interface        = s.value(QStringLiteral("interface")).toString().trimmed();
    c.watch.repair           = s.value(QStringLiteral("repair"), c.watch.repair).toBool();
    c.watch.dhcpServer       = QHostAddress(s.value(QStringLiteral("dhcp_server")).toString()).toIPv4Address();
    c.watch.sweepMinutes     = std::max(1, s.value(QStringLiteral("sweep_minutes"), c.watch.sweepMinutes).toInt());
    c.watch.dhcpMinutes      = std::max(5, s.value(QStringLiteral("dhcp_minutes"), c.watch.dhcpMinutes).toInt());
    s.endGroup();
    return c;
}

Guard::Guard(GuardConfig config, QObject* parent) : QObject(parent), m_config(std::move(config)) {}

Guard::~Guard() = default;

bool Guard::start() {
    if (!QDir().mkpath(m_config.dataDir)) {
        m_error = QStringLiteral("cannot create ") + m_config.dataDir;
        return false;
    }
    // What the owner changed on the dashboard: kept apart from the settings
    // file, which on the Pi image is on a read-only system partition.
    {
        QFile f(m_config.dataDir + QStringLiteral("/settings.json"));
        if (f.open(QIODevice::ReadOnly)) {
            const QJsonObject o = QJsonDocument::fromJson(f.readAll()).object();
            for (const QJsonValue& v : o.value(QStringLiteral("allow")).toArray()) m_userAllowed.append(v.toString());
            if (o.contains(QStringLiteral("blocking"))) m_config.blocking = o.value(QStringLiteral("blocking")).toBool();
        }
    }
    QStringList allowed = m_config.allowed + m_userAllowed;
    allowed.removeDuplicates();
    m_lists = std::make_unique<shadow::BlocklistStore>(m_config.dataDir + QStringLiteral("/lists"),
                                                       m_config.lists, allowed);
    m_lists->load();
    m_upstream = std::make_unique<shadow::DohUpstream>(m_config.upstreams);
    m_dns = std::make_unique<shadow::DnsFilter>(m_lists->current(), m_upstream.get());
    m_dns->setBlockingEnabled(m_config.blocking);
    m_pauseTimer.setSingleShot(true);
    connect(&m_pauseTimer, &QTimer::timeout, this, [this]() { setBlocking(true); });
    connect(m_lists.get(), &shadow::BlocklistStore::changed, this, [this]() {
        m_dns->setBlocklist(m_lists->current());
        qInfo("[guard] block lists: %d names", m_lists->current()->size());
    });

    QHostAddress router;
    if (m_config.router == QStringLiteral("auto")) router = shadow::defaultRoute().gateway;
    else if (m_config.router != QStringLiteral("off")) router = QHostAddress(m_config.router);
    if (!router.isNull()) {
        m_router = std::make_unique<shadow::UdpUpstream>(router);
        m_dns->setLocalUpstream(m_router.get());
    }

    if (!m_dns->listen(m_config.dnsAddress, m_config.dnsPort)) {
        m_error = QStringLiteral("DNS on port ") + QString::number(m_config.dnsPort) + QStringLiteral(": ") +
                  m_dns->errorString();
        return false;
    }
    qInfo("[guard] DNS on %s:%u, %d names blocked, upstream %s, home names to %s",
          qPrintable(m_config.dnsAddress.toString()), m_dns->port(), m_lists->current()->size(),
          qPrintable(m_upstream->describe()), router.isNull() ? "nowhere" : qPrintable(router.toString()));

    // Lists: now, then every few hours. The first update waits a little so the
    // network has come up after boot.
    QTimer::singleShot(5000, m_lists.get(), [this]() { m_lists->update(); });
    m_listTimer.setInterval(m_config.listUpdateHours * 3600 * 1000);
    connect(&m_listTimer, &QTimer::timeout, m_lists.get(), [this]() { m_lists->update(); });
    m_listTimer.start();

    m_incidents = shadow::IncidentLog(m_config.dataDir + QStringLiteral("/incidents.json"));
    m_incidents.load();
    if (m_config.watchEnabled) {
        m_watch = std::make_unique<NetWatch>(m_config.watch, m_config.dataDir + QStringLiteral("/network.json"),
                                             &m_incidents);
        if (!m_watch->start())
            qWarning("[guard] not watching the network: %s", qPrintable(m_watch->errorString()));
    }
    if (m_config.dashboard) startDashboard();
    writeConsole();
    return true;
}

QJsonObject Guard::status() const {
    QJsonObject o;
    o[QStringLiteral("dns")]   = m_dns ? m_dns->stats() : QJsonObject();
    if (m_pausedUntil > 0)
        o[QStringLiteral("paused_until")] = QDateTime::fromMSecsSinceEpoch(m_pausedUntil).toUTC().toString(Qt::ISODate);
    o[QStringLiteral("lists")] = m_lists ? m_lists->status() : QJsonArray();
    o[QStringLiteral("allow")] = m_lists ? QJsonArray::fromStringList(m_lists->allowed()) : QJsonArray();
    o[QStringLiteral("open_incidents")] = m_incidents.openCount();
    if (m_watch) o[QStringLiteral("network")] = m_watch->status();
    return o;
}

void Guard::applyAllowList() {
    QStringList all = m_config.allowed + m_userAllowed;
    all.removeDuplicates();
    m_lists->setAllowed(all);
}

void Guard::saveSettings() const {
    QSaveFile f(m_config.dataDir + QStringLiteral("/settings.json"));
    if (!f.open(QIODevice::WriteOnly)) return;
    // A pause is not kept: after a restart blocking is on again.
    const bool blocking = m_dns ? (m_dns->blockingEnabled() || m_pausedUntil > 0) : m_config.blocking;
    f.write(QJsonDocument(QJsonObject{{QStringLiteral("blocking"), blocking},
                                      {QStringLiteral("allow"), QJsonArray::fromStringList(m_userAllowed)}})
                .toJson());
    f.commit();
}

void Guard::setBlocking(bool on, int minutes) {
    m_pauseTimer.stop();
    m_pausedUntil = 0;
    if (!on && minutes > 0) {
        m_pausedUntil = QDateTime::currentMSecsSinceEpoch() + qint64(minutes) * 60 * 1000;
        m_pauseTimer.start(minutes * 60 * 1000);
    }
    m_dns->setBlockingEnabled(on);
    qInfo("[guard] blocking %s", on ? "on" : minutes > 0 ? qPrintable(QStringLiteral("paused for %1 min").arg(minutes)) : "off");
    saveSettings();
}

bool Guard::allow(const QString& name) {
    const QByteArray n = shadow::Blocklist::normalise(name.toLatin1());
    if (n.isEmpty()) return false;
    const QString s = QString::fromLatin1(n);
    if (!m_userAllowed.contains(s)) m_userAllowed.append(s);
    m_userAllowed.sort();
    applyAllowList();
    saveSettings();
    return true;
}

bool Guard::unallow(const QString& name) {
    const QString s = QString::fromLatin1(shadow::Blocklist::normalise(name.toLatin1()));
    if (!m_userAllowed.removeAll(s)) return false;
    applyAllowList();
    saveSettings();
    return true;
}

void Guard::updateLists() {
    m_lists->update();
}

QJsonArray Guard::devices() const {
    QHash<QString, QJsonObject> dnsByAddress;
    if (m_dns)
        for (const QJsonValue& v : m_dns->stats().value(QStringLiteral("clients")).toArray())
            dnsByAddress.insert(v.toObject().value(QStringLiteral("address")).toString(), v.toObject());
    QJsonArray out;
    QSet<QString> seen;
    if (m_watch) {
        for (const QJsonValue& v : m_watch->devices()) {
            QJsonObject d = v.toObject();
            const QString ip = d.value(QStringLiteral("ip")).toString();
            seen.insert(ip);
            const QJsonObject c = dnsByAddress.value(ip);
            d[QStringLiteral("queries")] = c.value(QStringLiteral("queries")).toInteger();
            d[QStringLiteral("blocked")] = c.value(QStringLiteral("blocked")).toInteger();
            out.append(d);
        }
    }
    // Devices that use the DNS but the watch has not placed (another network, a VPN, loopback).
    for (auto it = dnsByAddress.cbegin(); it != dnsByAddress.cend(); ++it) {
        if (seen.contains(it.key())) continue;
        out.append(QJsonObject{{QStringLiteral("ip"), it.key()},
                               {QStringLiteral("queries"), it->value(QStringLiteral("queries")).toInteger()},
                               {QStringLiteral("blocked"), it->value(QStringLiteral("blocked")).toInteger()},
                               {QStringLiteral("last_seen"), it->value(QStringLiteral("last_seen"))}});
    }
    return out;
}

namespace {
QStringList boxAddresses() {
    QStringList out;
    for (const QNetworkInterface& i : QNetworkInterface::allInterfaces()) {
        if (!(i.flags() & QNetworkInterface::IsUp) || (i.flags() & QNetworkInterface::IsLoopBack)) continue;
        for (const QNetworkAddressEntry& e : i.addressEntries())
            if (e.ip().protocol() == QAbstractSocket::IPv4Protocol) out.append(e.ip().toString());
    }
    return out;
}
}  // namespace

void Guard::startDashboard() {
    QStringList codeFiles{m_config.dataDir + QStringLiteral("/setup-code.txt")};
    if (!m_config.setupCodeFile.isEmpty()) codeFiles.append(m_config.setupCodeFile);
    m_auth = std::make_unique<DashboardAuth>(m_config.dataDir + QStringLiteral("/auth.json"), codeFiles);

    // The certificate names: shadowcypher.local, this machine's own .local
    // name, and every address the box has now.
    QStringList names{QStringLiteral("shadowcypher.local")};
    const QString host = QHostInfo::localHostName();
    if (!host.isEmpty() && host != QStringLiteral("localhost")) names.append(host + QStringLiteral(".local"));
    names.append(boxAddresses());
    names.removeDuplicates();
    QString error;
    const TlsIdentity id = loadOrCreateIdentity(m_config.dataDir + QStringLiteral("/tls"), names, &error);
    if (id.key.isNull()) {
        qWarning("[guard] no dashboard: %s", qPrintable(error));
        return;
    }
    m_fingerprint = id.fingerprint;
    m_web = std::make_unique<WebServer>(this, m_auth.get(), id);
    if (!m_web->listen(m_config.dashboardAddress, m_config.httpsPort, m_config.httpPort)) {
        qWarning("[guard] no dashboard: %s", qPrintable(m_web->errorString()));
        m_web.reset();
        return;
    }
    qInfo("[guard] dashboard on https port %u, certificate SHA-256 %s", m_web->httpsPort(), qPrintable(m_fingerprint));
    if (!m_auth->hasPassword())
        qInfo("[guard] no password set yet: setup code %s", qPrintable(m_auth->setupCode()));
}

// What the box's own screen shows: where the dashboard is, how to check it is
// really the box, and the setup code until a password is set.
void Guard::writeConsole() const {
    if (m_config.consoleFile.isEmpty()) return;
    QString text = QStringLiteral("\n  ShadowCypher Guard\n\n");
    const QStringList addresses = boxAddresses();
    if (m_web) {
        const QString port = m_web->httpsPort() == 443 ? QString() : QStringLiteral(":%1").arg(m_web->httpsPort());
        text += QStringLiteral("  Dashboard:    https://shadowcypher.local%1/\n").arg(port);
        for (const QString& a : addresses) text += QStringLiteral("                https://%1%2/\n").arg(a, port);
        text += QStringLiteral("\n  Certificate fingerprint (SHA-256), to check in your browser:\n  %1\n").arg(m_fingerprint);
        if (m_auth && !m_auth->hasPassword())
            text += QStringLiteral("\n  Setup code:   %1\n").arg(m_auth->setupCode());
    }
    text += QStringLiteral("\n  DNS server:   %1\n  Set this as the DNS server in your router's DHCP settings.\n\n")
                .arg(addresses.isEmpty() ? QStringLiteral("(no address yet)") : addresses.join(QStringLiteral(", ")));
    QDir().mkpath(QFileInfo(m_config.consoleFile).absolutePath());
    QSaveFile f(m_config.consoleFile);
    if (f.open(QIODevice::WriteOnly)) {
        f.write(text.toUtf8());
        f.commit();
    }
}
