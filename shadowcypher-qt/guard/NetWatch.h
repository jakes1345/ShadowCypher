#pragma once
#include "ArpWatch.h"
#include "DhcpProbe.h"
#include "IncidentLog.h"
#include "RaWatch.h"
#include <QHostAddress>
#include <QJsonObject>
#include <QObject>
#include <QTimer>
#include <memory>

class QSocketNotifier;
class QUdpSocket;

// The box's watch on its own network segment (Linux only: it reads and sends
// raw frames, which needs CAP_NET_RAW, and asks for DHCP offers on port 68,
// which needs CAP_NET_BIND_SERVICE).
//
//  - Listens to every ARP message it can see and sweeps the network every
//    few minutes asking each address who has it (ArpWatch).
//  - When a device answers for the router while the router is still there,
//    it pushes back: it tells every device, a few times a second, where the
//    router really is, for as long as the impostor keeps at it. That undoes
//    the lie on devices that listen, and most do; it is a tug of war, not a
//    wall, and the incident says so. It never does this for a router that
//    has gone quiet, so it cannot keep a replaced router's old address alive.
//  - Asks for DHCP offers every half hour and reports servers other than the
//    router (DhcpProbe).
//  - Listens for IPv6 router advertisements (RaWatch).
class NetWatch : public QObject {
    Q_OBJECT
public:
    struct Settings {
        QString interface;          // empty: the default route's
        bool    repair = true;      // push back against router impersonation
        quint32 dhcpServer = 0;     // the DHCP server the owner confirmed; 0: the router
        int     sweepMinutes = 5;
        int     dhcpMinutes = 30;
    };

    NetWatch(Settings settings, QString statePath, shadow::IncidentLog* incidents, QObject* parent = nullptr);
    ~NetWatch() override;

    // Opens the sockets. Returns false (with errorString) if none could be:
    // the box then still blocks ads, it just cannot watch the network.
    bool start();
    QString errorString() const { return m_error; }

    QJsonObject status() const;
    QJsonArray  devices() const;

signals:
    void incident(const QJsonObject& incident, bool isNew);

private:
    void readArp();
    void readRa();
    void sweep();
    void sweepStep();
    void askRouter();
    void repairTick();
    void dhcpProbe();
    void record(const QString& type, const QString& severity, const QString& subject, const QString& description);
    void loadState();
    void saveState();
    bool sendFrame(const QByteArray& frame);
    qint64 now() const;

    Settings                 m_settings;
    QString                  m_statePath;
    shadow::IncidentLog*     m_incidents;
    QString                  m_error;

    QString    m_iface;
    int        m_ifindex = 0;
    QByteArray m_mac;
    quint32    m_ip = 0;
    quint32    m_netmask = 0;
    quint32    m_gateway = 0;

    std::unique_ptr<shadow::ArpWatch> m_arp;
    std::unique_ptr<shadow::RaWatch>  m_ra;
    int              m_arpFd = -1;
    int              m_raFd = -1;
    QSocketNotifier* m_arpNotifier = nullptr;
    QSocketNotifier* m_raNotifier = nullptr;

    QTimer  m_sweepTimer, m_sweepStepTimer, m_routerTimer, m_repairTimer, m_dhcpTimer, m_saveTimer;
    quint32 m_sweepNext = 0, m_sweepEnd = 0;
    qint64  m_lastSweepMs = 0;
    int     m_repairsSent = 0;
    qint64  m_lastRepairMs = 0;
    qint64  m_lastAskMs = 0;
    bool    m_repairing = false;

    QUdpSocket*     m_dhcp = nullptr;
    QByteArray      m_dhcpMac;          // made up, locally administered: the probe never takes a lease
    quint32         m_dhcpXid = 0;
    QList<shadow::DhcpOffer> m_offers;
    qint64          m_lastDhcpMs = 0;
    QJsonArray      m_lastOffers;
    QString         m_dhcpError;
};
