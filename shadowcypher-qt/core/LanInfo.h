#pragma once
#include <QByteArray>
#include <QHostAddress>
#include <QString>

namespace shadow {

struct DefaultRoute {
    QString      interface;   // e.g. "eth0"
    QHostAddress gateway;     // the router; null when there is no default route
};

// The IPv4 default route from the text of /proc/net/route: the line whose
// destination and mask are both 0 and that is up and goes through a gateway.
// When there are several, the one with the lowest metric.
DefaultRoute parseDefaultRoute(const QByteArray& procNetRoute);

// Reads /proc/net/route (Linux only; a null gateway elsewhere).
DefaultRoute defaultRoute();

}  // namespace shadow
