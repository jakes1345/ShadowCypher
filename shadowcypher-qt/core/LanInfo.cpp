#include "LanInfo.h"
#include <QFile>
#include <limits>

namespace shadow {

DefaultRoute parseDefaultRoute(const QByteArray& procNetRoute) {
    constexpr uint kUp = 0x1, kGateway = 0x2;
    DefaultRoute best;
    uint bestMetric = std::numeric_limits<uint>::max();
    const QList<QByteArray> lines = procNetRoute.split('\n');
    for (int i = 1; i < lines.size(); ++i) {   // the first line names the columns
        const QList<QByteArray> f = lines[i].simplified().split(' ');
        if (f.size() < 8) continue;
        bool ok1 = false, ok2 = false, ok3 = false, ok4 = false, ok5 = false;
        const uint dest   = f[1].toUInt(&ok1, 16);
        const uint gw     = f[2].toUInt(&ok2, 16);
        const uint flags  = f[3].toUInt(&ok3, 16);
        const uint metric = f[6].toUInt(&ok4);
        const uint mask   = f[7].toUInt(&ok5, 16);
        if (!(ok1 && ok2 && ok3 && ok4 && ok5)) continue;
        if (dest != 0 || mask != 0 || (flags & (kUp | kGateway)) != (kUp | kGateway) || gw == 0) continue;
        if (metric >= bestMetric) continue;
        // The kernel prints the address as a number in the machine's byte order;
        // on every machine Linux runs on that matters here, that is little-endian.
        const quint32 host = ((gw & 0xff) << 24) | ((gw & 0xff00) << 8) | ((gw >> 8) & 0xff00) | (gw >> 24);
        best = DefaultRoute{QString::fromLatin1(f[0]), QHostAddress(host)};
        bestMetric = metric;
    }
    return best;
}

DefaultRoute defaultRoute() {
    QFile f(QStringLiteral("/proc/net/route"));
    if (!f.open(QIODevice::ReadOnly)) return {};
    return parseDefaultRoute(f.readAll());
}

}  // namespace shadow
