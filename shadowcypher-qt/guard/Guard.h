#pragma once
#include "BlocklistStore.h"
#include "DnsFilter.h"
#include "IncidentLog.h"
#include "NetWatch.h"
#include <QHostAddress>
#include <QJsonObject>
#include <QObject>
#include <QTimer>
#include <QUrl>
#include <memory>

// shadowcypher-guard: ShadowCypher as a box on the home network. It is the
// network's DNS server, blocking ads, trackers and malware hosts for every
// device that uses it, and sending everything else out encrypted.
//
// Its settings live in one INI file (see GuardConfig::load); everything it
// keeps goes under the data directory named there.
struct GuardConfig {
    QString      dataDir = QStringLiteral("/var/lib/shadowcypher-guard");
    QHostAddress dnsAddress = QHostAddress::AnyIPv4;
    quint16      dnsPort = 53;
    bool         blocking = true;
    QList<QUrl>  upstreams;          // DNS over HTTPS resolvers, in order
    QString      router;             // "auto", "off" or an address: where home names go
    QList<shadow::BlocklistStore::Source> lists;
    QStringList  allowed;
    int          listUpdateHours = 24;
    NetWatch::Settings watch;
    bool         watchEnabled = true;

    bool         dashboard = true;
    QHostAddress dashboardAddress = QHostAddress::Any;
    quint16      httpsPort = 443;
    quint16      httpPort = 80;          // 0: do not redirect plain HTTP
    QString      setupCodeFile;          // another place to write the setup code (the Pi image: the boot partition)
    QString      consoleFile;            // what the box's own screen shows; empty: nowhere

    // Reads path. Keys that are missing keep the defaults above, which are
    // what the box ships with: Quad9 then Cloudflare over HTTPS, the
    // StevenBlack hosts list, the router found from the routing table.
    static GuardConfig load(const QString& path, QString* error = nullptr);
};

class DashboardAuth;
class WebServer;

class Guard : public QObject {
    Q_OBJECT
public:
    explicit Guard(GuardConfig config, QObject* parent = nullptr);
    ~Guard() override;
    bool start();
    QString errorString() const { return m_error; }

    QJsonObject status() const;
    QJsonArray  devices() const;   // what the watch saw, with each device's DNS counts

    // Blocking off, for minutes (0: until turned on again), or back on.
    void setBlocking(bool on, int minutes = 0);
    // The owner's allow list, kept in the data directory.
    bool allow(const QString& name);
    bool unallow(const QString& name);
    void updateLists();
    shadow::DnsFilter* dns() const { return m_dns.get(); }
    shadow::BlocklistStore* lists() const { return m_lists.get(); }
    shadow::IncidentLog* incidents() { return &m_incidents; }
    NetWatch* watch() const { return m_watch.get(); }
    WebServer* web() const { return m_web.get(); }
    QString dataDir() const { return m_config.dataDir; }

private:
    GuardConfig                              m_config;
    std::unique_ptr<shadow::BlocklistStore> m_lists;
    std::unique_ptr<shadow::DohUpstream>    m_upstream;
    std::unique_ptr<shadow::UdpUpstream>    m_router;
    std::unique_ptr<shadow::DnsFilter>      m_dns;
    shadow::IncidentLog                     m_incidents;
    std::unique_ptr<NetWatch>               m_watch;
    std::unique_ptr<DashboardAuth>          m_auth;
    std::unique_ptr<WebServer>              m_web;
    QString                                 m_fingerprint;
    void startDashboard();
    void writeConsole() const;
    QTimer                                  m_listTimer;
    QTimer                                  m_pauseTimer;
    qint64                                  m_pausedUntil = 0;
    QStringList                             m_userAllowed;
    void saveSettings() const;
    void applyAllowList();
    QString                                 m_error;
};
