#include "DashboardPage.h"
#include <QVBoxLayout>
#include <QHBoxLayout>
#include <QGridLayout>
#include <QScrollArea>
#include <QLabel>
#include <QDateTime>
#include <QFile>
#include <QDir>
#include <QProcess>
#include <QNetworkInterface>
#include <cmath>
#include <QStorageInfo>
#include <QRegularExpression>
#include <QtConcurrent/QtConcurrent>

DashboardPage::DashboardPage(IpcClient* ipc, QWidget* parent)
    : QWidget(parent), m_ipc(ipc)
{
    buildUi();

    m_timer = new QTimer(this);
    m_timer->setInterval(1500);
    connect(m_timer, &QTimer::timeout, this, &DashboardPage::tick);
    m_timer->start();

    if (m_ipc) {
        connect(m_ipc, &IpcClient::resultReady, this, &DashboardPage::onIpcResult);
        connect(m_ipc, &IpcClient::connected, this, [this]() {
            m_terminal->log("Shadow daemon connected", "SUCCESS");
            setDaemonOnline(true);
            m_ghostReqId = m_ipc->call("ghost_mode_status");
            m_aiReqId    = m_ipc->call("get_ai_model");
        });
        connect(m_ipc, &IpcClient::disconnected, this, [this]() {
            m_terminal->log("Shadow daemon offline — retrying…", "WARNING");
            setDaemonOnline(false);
        });
    }

    m_terminal->log("ShadowCypher started. Waiting for the background daemon…", "SYSTEM");
    m_lastNetTime = QDateTime::currentMSecsSinceEpoch();
}

void DashboardPage::buildUi() {
    auto* scroll = new QScrollArea(this);
    scroll->setWidgetResizable(true);
    scroll->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    scroll->setStyleSheet("QScrollArea { border: none; background: transparent; }");

    auto* root = new QWidget;
    auto* lay  = new QVBoxLayout(root);
    lay->setContentsMargins(20, 14, 20, 20);
    lay->setSpacing(14);

    // ── Header ──
    auto* headerRow = new QHBoxLayout;
    auto* titleLbl = new QLabel;
    titleLbl->setText("<span style='font-weight:900;font-size:16px;color:#00d4ff;letter-spacing:2px;'>SHADOW_NODE_HUD</span>");
    titleLbl->setTextFormat(Qt::RichText);
    headerRow->addWidget(titleLbl);
    headerRow->addStretch();
    m_statusLabel = new QLabel;
    m_statusLabel->setTextFormat(Qt::RichText);
    headerRow->addWidget(m_statusLabel);
    lay->addLayout(headerRow);

    // ── Gauge + Stats Row ──
    auto* gaugeRow = new QHBoxLayout;
    gaugeRow->setSpacing(20);

    // Gauges panel
    auto* gaugesBox = new QHBoxLayout;
    gaugesBox->setSpacing(15);
    m_cpuGauge  = new ArcGauge("CPU LOAD",  "%", QColor("#00ff9d"), 125, this);
    m_ramGauge  = new ArcGauge("MEMORY",    "%", QColor("#9966ff"), 125, this);
    m_diskGauge = new ArcGauge("DISK",      "%", QColor("#ff9900"), 125, this);

    auto* gaugesContainer = new QWidget;
    gaugesContainer->setStyleSheet(
        "QWidget { background: rgba(180,74,255,0.03); border: 1px solid rgba(180,74,255,0.12); "
        "border-radius: 12px; padding: 8px; }"
    );
    auto* gaugesLayout = new QHBoxLayout(gaugesContainer);
    gaugesLayout->setSpacing(15);
    gaugesLayout->addWidget(m_cpuGauge);
    gaugesLayout->addWidget(m_ramGauge);
    gaugesLayout->addWidget(m_diskGauge);
    gaugeRow->addWidget(gaugesContainer);

    // Stats grid
    auto* statsGrid = new QGridLayout;
    statsGrid->setSpacing(8);
    // Every tile shows a measured value, or "—" until there is one.
    m_statAi        = new MiniStat("LOCAL_AI",           "—",            "#8b5cf6", this);
    m_statIncidents = new MiniStat("OPEN_INCIDENTS",     "—",            "#f43f5e", this);
    m_statUptime    = new MiniStat("DAEMON_UPTIME",      "—",            "#38bdf8", this);
    m_statGhost     = new MiniStat("GHOST_MODE",         "—",            "#fbbf24", this);
    m_statLogged    = new MiniStat("INCIDENTS_LOGGED",   "—",            "#f97316", this);
    m_statNet       = new MiniStat("NETWORK_IO",         "0 B/s",        "#64748b", this);

    QList<MiniStat*> stats = {
        m_statAi, m_statIncidents, m_statUptime,
        m_statGhost, m_statLogged, m_statNet
    };
    for (int i = 0; i < stats.size(); ++i)
        statsGrid->addWidget(stats[i], i / 3, i % 3);

    auto* statsContainer = new QWidget;
    statsContainer->setLayout(statsGrid);
    gaugeRow->addWidget(statsContainer);
    lay->addLayout(gaugeRow);

    // ── Mission Telemetry ──
    auto* feedLbl = new QLabel;
    feedLbl->setText("<span style='font-weight:800;color:#94a3b8;font-size:11px;letter-spacing:2px;'>MISSION TELEMETRY</span>");
    feedLbl->setTextFormat(Qt::RichText);
    lay->addWidget(feedLbl);

    m_terminal = new TacticalTerminal(this);
    m_terminal->setMinimumHeight(180);
    lay->addWidget(m_terminal);

    scroll->setWidget(root);
    auto* outer = new QVBoxLayout(this);
    outer->setContentsMargins(0, 0, 0, 0);
    outer->addWidget(scroll);
    setDaemonOnline(false);
}

void DashboardPage::setDaemonOnline(bool online) {
    m_statusLabel->setText(online
        ? "<span style='color:#10b981;font-weight:700;'>● DAEMON CONNECTED</span>"
        : "<span style='color:#94a3b8;font-weight:700;'>● DAEMON OFFLINE</span>");
    if (!online) {
        m_statIncidents->setValue("—");
        m_statUptime->setValue("—");
        m_statGhost->setValue("—");
        m_statLogged->setValue("—");
        m_statAi->setValue("—");
    }
}

void DashboardPage::tick() {
    if (!isVisible()) return;
    refreshLocalMetrics();
    if (m_ipc && m_ipc->isConnected()) {
        requestDaemonStats();
        // Ghost status runs systemctl, and the model list asks Ollama: less often.
        if (m_ticks % 10 == 0) m_ghostReqId = m_ipc->call("ghost_mode_status");
        if (m_ticks % 20 == 0) m_aiReqId    = m_ipc->call("get_ai_model");
    }
    ++m_ticks;
}

void DashboardPage::refreshLocalMetrics() {
    refreshCpu();
    refreshRam();
    refreshDisk();
    updateNetSpeed();
}

// ── Disk — QStorageInfo works on all platforms ──────────────────────────────
void DashboardPage::refreshDisk() {
    QStorageInfo info = QStorageInfo::root();
    if (info.isValid() && info.bytesTotal() > 0)
        m_diskGauge->setValue(100.0 * (info.bytesTotal() - info.bytesAvailable())
                              / info.bytesTotal());
}

// ── CPU ─────────────────────────────────────────────────────────────────────
#if defined(Q_OS_LINUX)
void DashboardPage::refreshCpu() {
    static qint64 prevIdle = 0, prevTotal = 0;
    QFile f("/proc/stat");
    if (!f.open(QIODevice::ReadOnly)) return;
    QList<QByteArray> p = f.readLine().split(' ');
    f.close();
    p.removeAll("");
    if (p.size() < 5) return;
    qint64 user = p[1].toLongLong(), nice = p[2].toLongLong(),
           sys  = p[3].toLongLong(), idle = p[4].toLongLong(),
           iow  = p.size() > 5 ? p[5].toLongLong() : 0,
           irq  = p.size() > 6 ? p[6].toLongLong() : 0,
           sirq = p.size() > 7 ? p[7].toLongLong() : 0;
    qint64 totalIdle = idle + iow;
    qint64 total     = user + nice + sys + idle + iow + irq + sirq;
    qint64 dT = total - prevTotal, dI = totalIdle - prevIdle;
    double cpu = dT > 0 ? 100.0 * (dT - dI) / dT : 0.0;
    prevTotal = total; prevIdle = totalIdle;
    m_cpuGauge->setValue(cpu);
}

void DashboardPage::refreshRam() {
    QFile f("/proc/meminfo");
    if (!f.open(QIODevice::ReadOnly)) return;
    qint64 total = 0, avail = 0;
    // readAll: /proc files report size 0, so atEnd() is true before anything is read.
    for (QByteArray line : f.readAll().split('\n')) {
        line = line.trimmed();
        if (line.startsWith("MemTotal:"))
            total = line.split(':').last().trimmed().split(' ').first().toLongLong();
        else if (line.startsWith("MemAvailable:"))
            avail = line.split(':').last().trimmed().split(' ').first().toLongLong();
    }
    f.close();
    if (total > 0) m_ramGauge->setValue(100.0 * (total - avail) / total);
}

void DashboardPage::updateNetSpeed() {
    qint64 now = QDateTime::currentMSecsSinceEpoch();
    qint64 dt  = now - m_lastNetTime;
    if (dt <= 0) return;
    qint64 total = 0;
    QFile f("/proc/net/dev");
    if (f.open(QIODevice::ReadOnly)) {
        QList<QByteArray> lines = f.readAll().split('\n');   // /proc reports size 0; read it whole
        for (int i = 2; i < lines.size(); ++i) {              // skip the two header lines
            const QByteArray line = lines[i].trimmed();
            if (line.isEmpty() || line.startsWith("lo:")) continue;
            QByteArray vals = line.split(':').last().trimmed();
            QList<QByteArray> cols = vals.split(' ');
            cols.removeAll("");
            if (cols.size() >= 9)
                total += cols[0].toLongLong() + cols[8].toLongLong();
        }
        f.close();
    }
    double bps = (m_lastNetBytes > 0 && total > m_lastNetBytes)
                 ? (total - m_lastNetBytes) * 1000.0 / dt : 0.0;
    m_lastNetBytes = total; m_lastNetTime = now;
    QString spd;
    if (bps >= 1048576)  spd = QString::number(bps / 1048576, 'f', 1) + " MB/s";
    else if (bps >= 1024) spd = QString::number(bps / 1024,   'f', 1) + " KB/s";
    else                  spd = QString::number((int)bps)               + " B/s";
    m_statNet->setValue(spd);
}


#elif defined(Q_OS_MACOS)
void DashboardPage::refreshCpu() {
    auto* w = new QFutureWatcher<double>(this);
    connect(w, &QFutureWatcher<double>::finished, this, [this, w]() {
        m_cpuGauge->setValue(w->result()); w->deleteLater();
    });
    w->setFuture(QtConcurrent::run([]() -> double {
        QProcess p;
        p.start("top", {"-l", "1", "-n", "0"});
        if (!p.waitForFinished(3000)) return 0.0;
        QString out = p.readAllStandardOutput();
        QRegularExpression re(R"((\d+\.\d+)%\s+idle)");
        auto m = re.match(out);
        return m.hasMatch() ? 100.0 - m.captured(1).toDouble() : 0.0;
    }));
}

void DashboardPage::refreshRam() {
    auto* w = new QFutureWatcher<double>(this);
    connect(w, &QFutureWatcher<double>::finished, this, [this, w]() {
        m_ramGauge->setValue(w->result()); w->deleteLater();
    });
    w->setFuture(QtConcurrent::run([]() -> double {
        // Total memory in bytes
        QProcess pmem;
        pmem.start("sysctl", {"-n", "hw.memsize"});
        pmem.waitForFinished(1000);
        qint64 total = pmem.readAllStandardOutput().trimmed().toLongLong();
        if (total <= 0) return 0.0;

        // vm_stat: parse Pages free + inactive + speculative as "available"
        QProcess pvms;
        pvms.start("vm_stat");
        pvms.waitForFinished(1000);
        QString vms = pvms.readAllStandardOutput();
        auto extractPages = [&](const QString& key) -> qint64 {
            QRegularExpression re(key + R"(:\s+(\d+))");
            auto m = re.match(vms);
            return m.hasMatch() ? m.captured(1).toLongLong() : 0;
        };
        qint64 pageSz = 4096;
        QProcess pps;
        pps.start("sysctl", {"-n", "hw.pagesize"});
        pps.waitForFinished(500);
        qint64 ps = pps.readAllStandardOutput().trimmed().toLongLong();
        if (ps > 0) pageSz = ps;

        qint64 free  = (extractPages("Pages free") +
                        extractPages("Pages inactive") +
                        extractPages("Pages speculative")) * pageSz;
        return 100.0 * (total - free) / total;
    }));
}

void DashboardPage::updateNetSpeed() {
    qint64 now = QDateTime::currentMSecsSinceEpoch();
    qint64 dt  = now - m_lastNetTime;
    if (dt <= 0) return;

    auto* w = new QFutureWatcher<qint64>(this);
    qint64 prev = m_lastNetBytes;
    qint64 prevTime = dt;
    connect(w, &QFutureWatcher<qint64>::finished, this, [this, w, prev, prevTime, now]() {
        qint64 total = w->result(); w->deleteLater();
        double bps = (prev > 0 && total > prev) ? (total - prev) * 1000.0 / prevTime : 0.0;
        m_lastNetBytes = total; m_lastNetTime = now;
        QString spd;
        if (bps >= 1048576)   spd = QString::number(bps / 1048576, 'f', 1) + " MB/s";
        else if (bps >= 1024) spd = QString::number(bps / 1024,    'f', 1) + " KB/s";
        else                  spd = QString::number((int)bps)                + " B/s";
        m_statNet->setValue(spd);
    });
    m_lastNetTime = now;
    w->setFuture(QtConcurrent::run([]() -> qint64 {
        // netstat -ibn: columns are Name Mtu Network Address Ipkts Ierrs Ibytes Opkts Oerrs Obytes
        QProcess p;
        p.start("netstat", {"-ibn"});
        if (!p.waitForFinished(2000)) return 0;
        qint64 total = 0;
        for (const QString& line : p.readAllStandardOutput().split('\n')) {
            if (!line.contains("<Link#")) continue;
            if (line.startsWith("lo")) continue;
            QStringList cols = line.split(' ', Qt::SkipEmptyParts);
            if (cols.size() >= 10) {
                total += cols[6].toLongLong() + cols[9].toLongLong();
            }
        }
        return total;
    }));
}


#elif defined(Q_OS_WIN)
void DashboardPage::refreshCpu() {
    auto* w = new QFutureWatcher<double>(this);
    connect(w, &QFutureWatcher<double>::finished, this, [this, w]() {
        m_cpuGauge->setValue(w->result()); w->deleteLater();
    });
    w->setFuture(QtConcurrent::run([]() -> double {
        QProcess p;
        p.start("wmic", {"cpu", "get", "loadpercentage", "/value"});
        if (!p.waitForFinished(3000)) return 0.0;
        QString out = p.readAllStandardOutput();
        QRegularExpression re(R"(LoadPercentage=(\d+))");
        auto m = re.match(out);
        return m.hasMatch() ? m.captured(1).toDouble() : 0.0;
    }));
}

void DashboardPage::refreshRam() {
    auto* w = new QFutureWatcher<double>(this);
    connect(w, &QFutureWatcher<double>::finished, this, [this, w]() {
        m_ramGauge->setValue(w->result()); w->deleteLater();
    });
    w->setFuture(QtConcurrent::run([]() -> double {
        QProcess p;
        p.start("wmic", {"OS", "get", "FreePhysicalMemory,TotalVisibleMemorySize", "/value"});
        if (!p.waitForFinished(3000)) return 0.0;
        QString out = p.readAllStandardOutput();
        QRegularExpression reFree(R"(FreePhysicalMemory=(\d+))");
        QRegularExpression reTotal(R"(TotalVisibleMemorySize=(\d+))");
        auto mFree  = reFree.match(out);
        auto mTotal = reTotal.match(out);
        if (!mFree.hasMatch() || !mTotal.hasMatch()) return 0.0;
        double free  = mFree.captured(1).toDouble();
        double total = mTotal.captured(1).toDouble();
        return total > 0 ? 100.0 * (total - free) / total : 0.0;
    }));
}

void DashboardPage::updateNetSpeed() {
    qint64 now = QDateTime::currentMSecsSinceEpoch();
    qint64 dt  = now - m_lastNetTime;
    if (dt <= 0) return;

    auto* w = new QFutureWatcher<qint64>(this);
    qint64 prev = m_lastNetBytes;
    connect(w, &QFutureWatcher<qint64>::finished, this, [this, w, prev, dt, now]() {
        qint64 total = w->result(); w->deleteLater();
        double bps = (prev > 0 && total > prev) ? (total - prev) * 1000.0 / dt : 0.0;
        m_lastNetBytes = total; m_lastNetTime = now;
        QString spd;
        if (bps >= 1048576)   spd = QString::number(bps / 1048576, 'f', 1) + " MB/s";
        else if (bps >= 1024) spd = QString::number(bps / 1024,    'f', 1) + " KB/s";
        else                  spd = QString::number((int)bps)                + " B/s";
        m_statNet->setValue(spd);
    });
    m_lastNetTime = now;
    w->setFuture(QtConcurrent::run([]() -> qint64 {
        // netstat -e: "Bytes   received    sent"
        QProcess p;
        p.start("netstat", {"-e"});
        if (!p.waitForFinished(2000)) return 0;
        QString out = p.readAllStandardOutput();
        QRegularExpression re(R"(Bytes\s+(\d+)\s+(\d+))");
        auto m = re.match(out);
        if (!m.hasMatch()) return 0;
        return m.captured(1).toLongLong() + m.captured(2).toLongLong();
    }));
}

#endif

void DashboardPage::requestDaemonStats() {
    m_summaryReqId = m_ipc->call("get_tactical_summary");
}

static QString formatUptime(qint64 secs) {
    const qint64 d = secs / 86400, h = (secs % 86400) / 3600, m = (secs % 3600) / 60, s = secs % 60;
    const QString hms = QString("%1:%2:%3").arg(h).arg(m, 2, 10, QChar('0')).arg(s, 2, 10, QChar('0'));
    return d > 0 ? QString("%1d %2").arg(d).arg(hms) : hms;
}

void DashboardPage::onIpcResult(int id, QJsonObject result) {
    if (id == m_summaryReqId) {
        m_statIncidents->setValue(QString::number(result["open_incidents"].toInt()));
        m_statLogged->setValue(QString::number(result["incidents_total"].toInt()));
        m_statUptime->setValue(formatUptime(static_cast<qint64>(result["uptime_seconds"].toDouble())));
    } else if (id == m_ghostReqId) {
        // Same test the Ghost page uses: Tor running and the kill-switch in place.
        if (result["active"].toBool())
            m_statGhost->setValue("ON");
        else if (result["tor"].toBool() || result["kill_switch"].toBool())
            m_statGhost->setValue("PARTIAL");
        else
            m_statGhost->setValue("OFF");
    } else if (id == m_aiReqId) {
        const QString model = result["model"].toString();
        m_statAi->setValue(model.isEmpty() || model == "ollama-unavailable" ? "NOT RUNNING" : model);
    }
}
