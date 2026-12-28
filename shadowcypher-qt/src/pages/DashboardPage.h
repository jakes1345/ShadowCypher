#pragma once
#include <QWidget>
#include <QLabel>
#include <QTimer>
#include <QFutureWatcher>
#include "../widgets/ArcGauge.h"
#include "../widgets/MiniStat.h"
#include "../widgets/TacticalTerminal.h"
#include "../ipc/IpcClient.h"

class DashboardPage : public QWidget {
    Q_OBJECT
public:
    explicit DashboardPage(IpcClient* ipc, QWidget* parent = nullptr);

private slots:
    void tick();
    void onIpcResult(int id, QJsonObject result);

private:
    IpcClient* m_ipc;
    QTimer*    m_timer;

    ArcGauge* m_cpuGauge;
    ArcGauge* m_ramGauge;
    ArcGauge* m_diskGauge;

    MiniStat* m_statAi;
    MiniStat* m_statIncidents;   // open incidents
    MiniStat* m_statUptime;
    MiniStat* m_statGhost;
    MiniStat* m_statLogged;      // every incident on record
    MiniStat* m_statNet;

    TacticalTerminal* m_terminal;
    QLabel* m_statusLabel;

    qint64 m_lastNetBytes = 0;
    qint64 m_lastNetTime  = 0;

    int m_ticks        = 0;
    int m_summaryReqId = -1;
    int m_ghostReqId   = -1;
    int m_aiReqId      = -1;

    void buildUi();
    void refreshLocalMetrics();
    void refreshCpu();
    void refreshRam();
    void refreshDisk();
    void requestDaemonStats();
    void updateNetSpeed();
    void setDaemonOnline(bool online);
};
