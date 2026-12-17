#include "DiskUtil.h"
#include <QProcess>
#include <QStringList>

QString DiskInfo::sizeText() const {
    // Disks are sold in powers of ten, so that is what people recognise.
    const double gb = bytes / 1e9;
    if (gb >= 1000.0) return QString::number(gb / 1000.0, 'f', gb >= 10000.0 ? 0 : 1) + " TB";
    return QString::number(gb, 'f', gb >= 100.0 ? 0 : 1) + " GB";
}

// What to call the disk: its model, or what kind it is when it reports none
// (a virtual machine's disks do not).
QString DiskInfo::name() const {
    if (!model.isEmpty()) return model;
    if (!transport.isEmpty()) return transport.toUpper() + " disk";
    return QStringLiteral("Disk");
}

QString DiskInfo::label() const {
    return QString("%1 — %2").arg(name(), sizeText());
}

QString DiskUtil::backend() {
    const QString fromEnv = qEnvironmentVariable("SHADOWOS_INSTALL_BACKEND");
    return fromEnv.isEmpty() ? QStringLiteral("/usr/local/bin/shadowos-install-to-disk") : fromEnv;
}

QVector<DiskInfo> DiskUtil::listDisks(QString* error) {
    QVector<DiskInfo> result;
    QProcess p;
    p.start(backend(), {"--list-disks"});
    if (!p.waitForFinished(15000) || p.exitStatus() != QProcess::NormalExit || p.exitCode() != 0) {
        if (error) {
            *error = p.error() == QProcess::FailedToStart
                ? QString("%1 could not be started.").arg(backend())
                : QString::fromUtf8(p.readAllStandardError()).trimmed();
            if (error->isEmpty()) *error = "The disks could not be listed.";
        }
        return result;
    }
    const QString out = QString::fromUtf8(p.readAllStandardOutput());
    for (const QString& line : out.split('\n', Qt::SkipEmptyParts)) {
        const QStringList f = line.split('\t');
        if (f.size() < 6) continue;
        DiskInfo d;
        d.path      = f[0];
        d.bytes     = f[1].toLongLong();
        d.model     = f[2].trimmed();
        d.transport = f[3].trimmed();
        d.removable = f[4].trimmed() == "1";
        d.problem   = f[5].trimmed();
        result.append(d);
    }
    return result;
}
