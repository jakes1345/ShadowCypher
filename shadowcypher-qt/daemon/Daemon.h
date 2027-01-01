#pragma once
#include <QSet>
#include "../core/CveEnrichment.h"
#include "../core/CveStore.h"
#include "../core/HardwareWatch.h"
#include "../core/NativeTools.h"
#include <QObject>
#include <QStandardPaths>
#include <QJsonArray>
#include <QJsonObject>
#include <QDateTime>
#include <QMutex>
#include <QElapsedTimer>
#include <atomic>
#include <optional>

#ifdef Q_OS_WIN
#  include <QTcpServer>
#  include <QTcpSocket>
using Server = QTcpServer;
using Socket = QTcpSocket;
#else
#  include <QLocalServer>
#  include <QLocalSocket>
using Server = QLocalServer;
using Socket = QLocalSocket;
#endif

// ── CounterIntel scan state ───────────────────────────────────────────────────
struct CiCheck {
    QString status;   // "ok" | "warning" | "alert" | "unknown" | "info" | "pending" | "error"
    QString detail;
};
struct CiState {
    QMap<QString, CiCheck> checks;
    QJsonArray findings;
    bool complete = false;
    int alertCount = 0;
    QString maxSeverity = "none";
};

// ── Daemon ────────────────────────────────────────────────────────────────────
class Daemon : public QObject {
    Q_OBJECT
public:
    explicit Daemon(QObject* parent = nullptr);
    bool start();

private slots:
    void onNewConnection();
    void onReadyRead();
    void onDisconnected();

private:
    // ── Dispatch ──────────────────────────────────────────────────────────────
    QJsonValue dispatch(const QString& method, const QJsonObject& params);

    // ── Handlers ──────────────────────────────────────────────────────────────
    QJsonValue handleGetTacticalSummary();
    QJsonValue handleGetDevices();
    QJsonValue handleGetIncidents();
    QJsonValue handleTriggerScan();
    void startAiChat(QIODevice* sock, const QJsonValue& id, const QJsonObject& p);
    QJsonValue handleGetAiModel();
    QJsonValue handleCveFeedRecent(const QJsonObject& p);
    QJsonValue handleCveFeedSearch(const QJsonObject& p);
    QJsonValue handleCveFeedScan(const QJsonObject& p);
    QJsonValue handleCveFeedSync(const QJsonObject& p);
    QJsonValue handleCveFeedStatus();
    QJsonObject cachedCves(const QJsonArray& cves) const;
    void runCveSync(int days);
    QJsonValue handleCounterIntelScan();
    QJsonValue handleCounterIntelStatus();
    QJsonValue handleGhostStatus();
    QJsonValue handleGhostEnable();
    QJsonValue handleGhostDisable();

    // ── Counter-intel background helpers ─────────────────────────────────────
    void runCounterIntelAsync();
    CiCheck checkArpSpoofing();
    CiCheck checkPromiscuous();
    CiCheck checkDnsLeak();
    CiCheck checkTrafficAnomaly();
    CiCheck checkRogueDhcp();
    CiCheck checkSslInterception();
    CiCheck checkOsintSelf();

    // ── Incident helpers ─────────────────────────────────────────────────────
    void loadState();
    void saveState();
    void addIncident(const QString& deviceIp, const QString& type,
                     const QString& description, const QString& severity);
    void reconcileDevices(const QJsonArray& fresh);
    void pollHardware();

    // ── Util ─────────────────────────────────────────────────────────────────
    void respond(QIODevice* sock, const QJsonValue& id, const QJsonValue& result);
    void respondError(QIODevice* sock, const QJsonValue& id, const QString& msg, int code = -32601);
    QJsonObject nvdSearch(const QString& query, int days = 0);
    QJsonArray  parseCveResponse(const QJsonObject& nvdResp);

    Server*             m_server;
#ifndef Q_OS_WIN
    QString             m_ipcSocket;  // resolved at construction to $XDG_RUNTIME_DIR/...
#else
    QByteArray          m_token;      // random per-session secret; client must send on connect
    QSet<QIODevice*>    m_authed;     // sockets that have passed token auth
#endif
    shadow::NativeTools m_tools;
    QString            m_ollamaUrl;    // Settings → Ollama endpoint
    QString            m_ollamaModel;  // Settings → model, empty for the first installed
    QElapsedTimer      m_uptime;
    QString            m_stateDir;
    QString            m_statePath;

    // ── Shared state (protected by m_mutex) ──────────────────────────────────
    mutable QMutex m_mutex;

    shadow::CveEnricher m_enricher{
        [](const QUrl& u) { return shadow::NativeTools::request(u, {}, false, {}, {}, 30000); },
        [] { return QDateTime::currentMSecsSinceEpoch(); }};
    shadow::CveStore m_cveStore{
        QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation)
        + QStringLiteral("/daemon/cve_cache.json")};
    std::atomic<bool> m_cveSyncing{false};
    std::atomic<int>  m_cveSyncFetched{0};
    QString           m_cveSyncError;  // guarded by m_mutex
    QJsonArray     m_devices;
    QJsonArray     m_incidents;
    shadow::HardwareWatch m_hardware;   // keyboards and adapters seen before
    QSet<QString>  m_knownMacs;           // every LAN device seen before, so "new device" means new
    bool           m_devicesBaselined = false;   // the first scan finished, even if it found nothing

    // ── Hardware watch (event-loop thread only) ──────────────────────────────
    QByteArray     m_hardwareSeen;       // what the last look read
    int            m_hardwareSettle = 0; // looks still owed after a change

    // ── Scan state ────────────────────────────────────────────────────────────
    std::atomic<bool>  m_scanRunning{false};
    shadow::Cancel     m_scanCancel;

    // ── Counter-intel state (protected by m_ciMutex) ─────────────────────────
    mutable QMutex     m_ciMutex;
    CiState            m_ciState;
    std::atomic<bool>  m_ciRunning{false};
};
