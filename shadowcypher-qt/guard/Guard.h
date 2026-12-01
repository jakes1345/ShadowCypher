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

    // Reads path. Keys that are missing keep the defaults above, which are
    // what the box ships with: Quad9 then Cloudflare over HTTPS, the
    // StevenBlack hosts list, the router found from the routing table.
    static GuardConfig load(const QString& path, QString* error = nullptr);
};

class Guard : public QObject {
    Q_OBJECT
public:
    explicit Guard(GuardConfig config, QObject* parent = nullptr);
    bool start();
    QString errorString() const { return m_error; }

    QJsonObject status() const;
    shadow::DnsFilter* dns() const { return m_dns.get(); }
    shadow::BlocklistStore* lists() const { return m_lists.get(); }
    shadow::IncidentLog* incidents() { return &m_incidents; }
    NetWatch* watch() const { return m_watch.get(); }

private:
    GuardConfig                              m_config;
    std::unique_ptr<shadow::BlocklistStore> m_lists;
    std::unique_ptr<shadow::DohUpstream>    m_upstream;
    std::unique_ptr<shadow::UdpUpstream>    m_router;
    std::unique_ptr<shadow::DnsFilter>      m_dns;
    shadow::IncidentLog                     m_incidents;
    std::unique_ptr<NetWatch>               m_watch;
    QTimer                                  m_listTimer;
    QString                                 m_error;
};
