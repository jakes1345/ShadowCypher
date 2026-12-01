#pragma once
#include <QList>
#include <QString>
#include <QStringList>

namespace shadow {

// Remote-control software on this computer: the tools that let someone else see the
// screen and use the mouse and keyboard from elsewhere. Phone scams that end in an
// emptied bank account almost always go through one: the caller talks the victim into
// installing it, or uses one already there. A tool found here is not proof of anything
// (plenty of people use one for their own family), so the check names what it found and
// whether it is running, and leaves the judgement to the owner.
//
// Linux only, from what the system shows any user: the programs running (/proc), the
// systemd units installed, and the commands on PATH. Nothing is changed.
struct RemoteTool {
    QString name;          // as people know it: "AnyDesk"
    QStringList processes; // program names as they run
    QStringList units;     // systemd unit files that start it; a trailing @ matches templated units
    QStringList commands;  // commands installed on PATH
};

// The tools looked for. Each name is the one the vendor's own Linux package installs.
const QList<RemoteTool>& knownRemoteTools();

struct RemoteFinding {
    QString name;
    bool running = false;
    QStringList evidence;  // "process anydesk", "unit anydesk.service", "command anydesk"
};

// The names of the programs running, read from procDir (normally /proc): each process's
// comm, and the base name of the first word of its command line, which comm cuts at 15
// characters.
QStringList runningPrograms(const QString& procDir);

// The systemd unit files present in unitDirs.
QStringList installedUnits(const QStringList& unitDirs);

// The commands of interest that exist as files in pathDirs.
QStringList installedCommands(const QStringList& pathDirs, const QStringList& wanted);

QList<RemoteFinding> findRemoteTools(const QStringList& programs, const QStringList& units,
                                     const QStringList& commands);

// What Counter-Intel shows: "ok" or "warning", and a sentence.
struct RemoteVerdict { QString status; QString detail; };
RemoteVerdict judgeRemoteTools(const QList<RemoteFinding>& found);

// The whole check against the running system.
RemoteVerdict checkRemoteAccess();

}  // namespace shadow
