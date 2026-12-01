#include "Guard.h"
#include "LanInfo.h"
#include <QDateTime>
#include <QDir>
#include <QFileInfo>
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

bool Guard::start() {
    if (!QDir().mkpath(m_config.dataDir)) {
        m_error = QStringLiteral("cannot create ") + m_config.dataDir;
        return false;
    }
    m_lists = std::make_unique<shadow::BlocklistStore>(m_config.dataDir + QStringLiteral("/lists"),
                                                       m_config.lists, m_config.allowed);
    m_lists->load();
    m_upstream = std::make_unique<shadow::DohUpstream>(m_config.upstreams);
    m_dns = std::make_unique<shadow::DnsFilter>(m_lists->current(), m_upstream.get());
    m_dns->setBlockingEnabled(m_config.blocking);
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
    return true;
}

QJsonObject Guard::status() const {
    QJsonObject o;
    o[QStringLiteral("dns")]   = m_dns ? m_dns->stats() : QJsonObject();
    o[QStringLiteral("lists")] = m_lists ? m_lists->status() : QJsonArray();
    o[QStringLiteral("allow")] = m_lists ? QJsonArray::fromStringList(m_lists->allowed()) : QJsonArray();
    o[QStringLiteral("open_incidents")] = m_incidents.openCount();
    if (m_watch) o[QStringLiteral("network")] = m_watch->status();
    return o;
}
