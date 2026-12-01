#include "RemoteAccess.h"
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSet>

namespace shadow {

const QList<RemoteTool>& knownRemoteTools() {
    static const QList<RemoteTool> tools = {
        {QStringLiteral("AnyDesk"), {QStringLiteral("anydesk")}, {QStringLiteral("anydesk.service")}, {QStringLiteral("anydesk")}},
        {QStringLiteral("TeamViewer"), {QStringLiteral("teamviewerd"), QStringLiteral("TeamViewer")},
         {QStringLiteral("teamviewerd.service")}, {QStringLiteral("teamviewer")}},
        {QStringLiteral("RustDesk"), {QStringLiteral("rustdesk")}, {QStringLiteral("rustdesk.service")}, {QStringLiteral("rustdesk")}},
        {QStringLiteral("Chrome Remote Desktop"),
         {QStringLiteral("chrome-remote-desktop-host"), QStringLiteral("remoting_me2me_host")},
         {QStringLiteral("chrome-remote-desktop@"), QStringLiteral("chrome-remote-desktop.service")}, {}},
        {QStringLiteral("NoMachine"), {QStringLiteral("nxserver.bin"), QStringLiteral("nxnode.bin"), QStringLiteral("nxd")},
         {QStringLiteral("nxserver.service")}, {}},
        {QStringLiteral("GNOME Remote Desktop"), {QStringLiteral("gnome-remote-desktop-daemon")}, {}, {}},
        {QStringLiteral("xrdp"), {QStringLiteral("xrdp"), QStringLiteral("xrdp-sesman")},
         {QStringLiteral("xrdp.service")}, {QStringLiteral("xrdp")}},
        {QStringLiteral("a VNC server"),
         {QStringLiteral("x11vnc"), QStringLiteral("Xvnc"), QStringLiteral("x0vncserver"), QStringLiteral("vino-server"),
          QStringLiteral("krfb"), QStringLiteral("wayvnc")},
         {QStringLiteral("x11vnc.service"), QStringLiteral("vncserver@")},
         {QStringLiteral("x11vnc"), QStringLiteral("x0vncserver"), QStringLiteral("wayvnc")}},
    };
    return tools;
}

static QByteArray readSmall(const QString& path) {
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) return {};
    return f.read(4096);
}

QStringList runningPrograms(const QString& procDir) {
    QSet<QString> names;
    const QDir proc(procDir);
    for (const QString& pid : proc.entryList(QDir::Dirs | QDir::NoDotAndDotDot)) {
        bool numeric = false;
        pid.toLongLong(&numeric);
        if (!numeric) continue;
        const QString comm = QString::fromUtf8(readSmall(proc.filePath(pid + QStringLiteral("/comm")))).trimmed();
        if (!comm.isEmpty()) names.insert(comm);
        const QByteArray cmdline = readSmall(proc.filePath(pid + QStringLiteral("/cmdline")));
        const QString argv0 = QString::fromUtf8(cmdline.left(cmdline.indexOf('\0')));
        if (!argv0.isEmpty()) names.insert(QFileInfo(argv0.section(' ', 0, 0)).fileName());
    }
    QStringList out(names.begin(), names.end());
    out.sort();
    return out;
}

QStringList installedUnits(const QStringList& unitDirs) {
    QSet<QString> units;
    for (const QString& dir : unitDirs)
        for (const QString& f : QDir(dir).entryList(QDir::Files | QDir::System))
            units.insert(f);
    QStringList out(units.begin(), units.end());
    out.sort();
    return out;
}

QStringList installedCommands(const QStringList& pathDirs, const QStringList& wanted) {
    QStringList out;
    for (const QString& cmd : wanted)
        for (const QString& dir : pathDirs)
            if (QFileInfo(QDir(dir).filePath(cmd)).isFile()) { out << cmd; break; }
    return out;
}

QList<RemoteFinding> findRemoteTools(const QStringList& programs, const QStringList& units,
                                     const QStringList& commands) {
    const QSet<QString> running(programs.begin(), programs.end());
    QList<RemoteFinding> out;
    for (const RemoteTool& t : knownRemoteTools()) {
        RemoteFinding f;
        f.name = t.name;
        for (const QString& p : t.processes)
            if (running.contains(p)) { f.running = true; f.evidence << QStringLiteral("running as %1").arg(p); }
        for (const QString& u : t.units) {
            for (const QString& have : units) {
                const bool match = u.endsWith('@') ? have.startsWith(u) : have == u;
                if (match && !f.evidence.contains(QStringLiteral("unit %1").arg(have)))
                    f.evidence << QStringLiteral("unit %1").arg(have);
            }
        }
        for (const QString& c : t.commands)
            if (commands.contains(c)) f.evidence << QStringLiteral("command %1").arg(c);
        if (!f.evidence.isEmpty()) out << f;
    }
    return out;
}

RemoteVerdict judgeRemoteTools(const QList<RemoteFinding>& found) {
    if (found.isEmpty())
        return {QStringLiteral("ok"),
                QStringLiteral("No remote-control software found (%1 kinds looked for).").arg(knownRemoteTools().size())};
    QStringList parts;
    for (const RemoteFinding& f : found)
        parts << QStringLiteral("%1, %2 (%3)").arg(f.name, f.running ? QStringLiteral("running") : QStringLiteral("installed"),
                                                   f.evidence.join(QStringLiteral(", ")));
    return {QStringLiteral("warning"),
            QStringLiteral("Remote-control software on this computer: %1. It lets someone elsewhere see the screen and "
                           "use the mouse and keyboard. If you did not install it, or someone asked you to on the phone, "
                           "uninstall it and change your banking and email passwords from another device. No real bank, "
                           "tech company or government office asks you to install one.")
                .arg(parts.join(QStringLiteral("; ")))};
}

RemoteVerdict checkRemoteAccess() {
    QStringList wanted;
    for (const RemoteTool& t : knownRemoteTools()) wanted << t.commands;
    const QStringList path = qEnvironmentVariable("PATH", QStringLiteral("/usr/local/bin:/usr/bin:/bin"))
                                 .split(':', Qt::SkipEmptyParts);
    const QStringList unitDirs = {
        QStringLiteral("/etc/systemd/system"), QStringLiteral("/usr/lib/systemd/system"),
        QStringLiteral("/lib/systemd/system"), QStringLiteral("/etc/systemd/system/multi-user.target.wants"),
        QStringLiteral("/etc/systemd/system/graphical.target.wants")};
    return judgeRemoteTools(findRemoteTools(runningPrograms(QStringLiteral("/proc")), installedUnits(unitDirs),
                                            installedCommands(path, wanted)));
}

}  // namespace shadow
