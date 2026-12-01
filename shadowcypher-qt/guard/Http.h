#pragma once
#include <QByteArray>
#include <QHash>
#include <QList>
#include <QPair>
#include <QString>
#include <optional>

// Just enough HTTP/1.1 for the dashboard: one request per connection, a
// body only with Content-Length, and hard limits on how much is read.
struct HttpRequest {
    QByteArray method;
    QString    path;     // decoded, without the query
    QString    query;
    QHash<QByteArray, QByteArray> headers;   // names in lower case
    QByteArray body;

    QByteArray header(const QByteArray& name) const { return headers.value(name.toLower()); }
    QByteArray cookie(const QByteArray& name) const;
};

struct HttpParse {
    enum State { NeedMore, Done, Bad, TooLarge } state = NeedMore;
    HttpRequest request;
};

constexpr int kMaxHeaderBytes = 16 * 1024;
constexpr int kMaxBodyBytes   = 64 * 1024;

HttpParse parseHttpRequest(const QByteArray& buffer);

QByteArray httpResponse(int status, const QByteArray& contentType, const QByteArray& body,
                        const QList<QPair<QByteArray, QByteArray>>& extraHeaders = {});
