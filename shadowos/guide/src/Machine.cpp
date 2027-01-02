#include "Machine.h"
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QStringList>

namespace {

QString word(const char* path) {
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) return {};
    return QString::fromUtf8(file.read(256)).trimmed();
}

// nmcli -t puts a backslash before a colon that is part of a name.
QStringList fields(const QString& line) {
    QStringList out(QString{});
    for (int i = 0; i < line.size(); ++i) {
        if (line[i] == '\\' && i + 1 < line.size()) out.last() += line[++i];
        else if (line[i] == ':') out += QString{};
        else out.last() += line[i];
    }
    return out;
}

} // namespace

namespace Machine {

bool live() { return QFile::exists("/etc/shadowos/live-iso"); }

QString livePassword() { return live() ? word("/etc/shadowos/live-password") : QString(); }

QString mode() {
    const QString on_record = word("/var/lib/shadowos/current-mode");
    static const QStringList known{"normal", "privacy", "ghost", "dev", "gaming"};
    return known.contains(on_record) ? on_record : QString("normal");
}

QString network(const QString& nmcli, bool* online) {
    *online = false;
    QString wifi;
    bool cable = false, has_wifi = false;
    for (const QString& line : nmcli.split('\n', Qt::SkipEmptyParts)) {
        const QStringList f = fields(line);
        if (f.size() < 3) continue;
        // "connected (externally)" is one somebody else set up: a bridge, say.
        const bool up = f[1] == "connected";
        if (f[0] == "wifi") {
            has_wifi = true;
            if (up) wifi = f[2];
        } else if (f[0] == "ethernet" && up) {
            cable = true;
        }
    }
    *online = cable || !wifi.isEmpty();
    if (cable) return "You are connected through a cable. There is nothing to do here.";
    if (!wifi.isEmpty()) return QString("You are connected to the Wi-Fi network “%1”.").arg(wifi);
    if (has_wifi) return "You are not connected yet. Choose your Wi-Fi network, or plug in a cable.";
    return "You are not connected, and ShadowOS sees no Wi-Fi in this computer. Plug in a cable.";
}

QString stampFile() {
    QString config = qEnvironmentVariable("XDG_CONFIG_HOME");
    if (config.isEmpty()) config = QDir::homePath() + "/.config";
    return config + "/shadowos/welcome.stamp";
}

bool seen() { return QFile::exists(stampFile()); }

bool setSeen() {
    QDir().mkpath(QFileInfo(stampFile()).path());
    QFile file(stampFile());
    return file.open(QIODevice::WriteOnly)
        && file.write(QDateTime::currentDateTime().toString(Qt::ISODate).toUtf8() + "\n") > 0;
}

} // namespace Machine
