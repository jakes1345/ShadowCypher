#include "CounterIntel.h"
#include <QHostAddress>
#include <QJsonObject>
#include <QPair>

namespace shadow {

bool isLocalResolver(const QString& address) {
    QString text = address.trimmed();
    const int scope = text.indexOf(QLatin1Char('%'));
    if (scope >= 0) text.truncate(scope);
    const QHostAddress a(text);
    if (a.isNull()) return false;
    if (a.isLoopback() || a.isLinkLocal()) return true;
    static const QList<QPair<QHostAddress, int>> local = {
        QHostAddress::parseSubnet(QStringLiteral("10.0.0.0/8")),
        QHostAddress::parseSubnet(QStringLiteral("172.16.0.0/12")),
        QHostAddress::parseSubnet(QStringLiteral("192.168.0.0/16")),
        QHostAddress::parseSubnet(QStringLiteral("fc00::/7")),
    };
    for (const auto& net : local)
        if (a.isInSubnet(net)) return true;
    return false;
}

QStringList parseResolvConf(const QByteArray& text) {
    QStringList out;
    for (const QString& line : QString::fromUtf8(text).split(QLatin1Char('\n'))) {
        const QStringList f = line.simplified().split(QLatin1Char(' '), Qt::SkipEmptyParts);
        if (f.size() >= 2 && f[0] == QLatin1String("nameserver")) out.append(f[1]);
    }
    return out;
}

bool resolverIsLocalOnly(const QStringList& servers) {
    if (servers.isEmpty()) return false;
    for (QString server : servers) {
        const int scope = server.indexOf(QLatin1Char('%'));
        if (scope >= 0) server.truncate(scope);
        if (server == QLatin1String("127.0.0.53") || server == QLatin1String("127.0.0.54")) return false;
        if (!QHostAddress(server).isLoopback()) return false;
    }
    return true;
}

QStringList parseResolvectlDns(const QByteArray& text) {
    QStringList out;
    for (const QString& line : QString::fromUtf8(text).split(QLatin1Char('\n'))) {
        // The label ends at the first ": "; IPv6 addresses have no space after a colon.
        const int colon = line.indexOf(QLatin1String(": "));
        if (colon < 0) continue;
        for (QString server : line.mid(colon + 2).split(QLatin1Char(' '), Qt::SkipEmptyParts)) {
            const int hash = server.indexOf(QLatin1Char('#'));
            if (hash >= 0) server.truncate(hash);
            if (!server.isEmpty() && !out.contains(server)) out.append(server);
        }
    }
    return out;
}

bool onlyResolvedStub(const QStringList& servers) {
    if (servers.isEmpty()) return false;
    for (const QString& s : servers)
        if (s != QLatin1String("127.0.0.53") && s != QLatin1String("127.0.0.54")) return false;
    return true;
}

NeighVerdict judgeNeighbours(const QJsonArray& neighbors, const QString& gatewayIp) {
    NeighVerdict v;
    const QHostAddress gateway(gatewayIp);
    if (gateway.isNull() || gateway.protocol() != QAbstractSocket::IPv4Protocol) return v;

    QList<QPair<QString, QString>> v4;  // ip, mac
    for (const QJsonValue& value : neighbors) {
        const QJsonObject n = value.toObject();
        const QString ip = n.value(QStringLiteral("ip")).toString();
        const QString mac = n.value(QStringLiteral("mac")).toString().toLower();
        const QHostAddress a(ip);
        if (a.isNull() || a.protocol() != QAbstractSocket::IPv4Protocol || mac.isEmpty()) continue;
        v4.append({ip, mac});
        if (a == gateway) v.gatewayMac = mac;
    }
    if (v.gatewayMac.isEmpty()) return v;   // the router is not in the table: cannot tell

    for (const auto& [ip, mac] : v4)
        if (mac == v.gatewayMac && QHostAddress(ip) != gateway && !v.sharedWith.contains(ip))
            v.sharedWith.append(ip);
    v.kind = v.sharedWith.isEmpty() ? NeighVerdict::Clean : NeighVerdict::Suspicious;
    return v;
}

CheckVerdict judgeTlsInterception(const TlsObservation& o, const QString& host) {
    static const QString kGoogle = QStringLiteral("Google Trust Services");
    if (!o.connected)
        return {QStringLiteral("unknown"),
                QStringLiteral("Could not reach %1 to look at its certificate%2")
                    .arg(host, o.error.isEmpty() ? QString() : QStringLiteral(" (") + o.error + QStringLiteral(")"))};
    const bool google = o.issuerOrg.contains(kGoogle, Qt::CaseInsensitive);
    if (google && o.verified)
        return {QStringLiteral("ok"),
                QStringLiteral("%1 presented Google's own certificate (issued by %2): HTTPS is not being decrypted on the way")
                    .arg(host, o.issuerOrg)};
    if (!google) {
        const QString issuer = o.issuerOrg.isEmpty() ? QStringLiteral("an unnamed issuer") : QStringLiteral("\"") + o.issuerOrg + QStringLiteral("\"");
        return {QStringLiteral("alert"),
                QStringLiteral("%1 presented a certificate from %2 instead of Google Trust Services%3. "
                               "Something between this machine and the internet is decrypting HTTPS: "
                               "a company proxy, antivirus web filter, or an attacker.")
                    .arg(host, issuer,
                         o.verified ? QStringLiteral(", and this machine trusts it (a CA was added to its trust store)")
                                    : QString())};
    }
    return {QStringLiteral("warning"),
            QStringLiteral("%1's certificate names Google Trust Services but did not verify against this machine's CAs: %2")
                .arg(host, o.error.isEmpty() ? QStringLiteral("unknown error") : o.error)};
}

}  // namespace shadow
