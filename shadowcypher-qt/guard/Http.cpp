#include "Http.h"
#include <QUrl>

QByteArray HttpRequest::cookie(const QByteArray& name) const {
    for (const QByteArray& part : header("cookie").split(';')) {
        const QByteArray p = part.trimmed();
        const int eq = p.indexOf('=');
        if (eq > 0 && p.left(eq) == name) return p.mid(eq + 1);
    }
    return {};
}

HttpParse parseHttpRequest(const QByteArray& buffer) {
    HttpParse r;
    const int end = buffer.indexOf("\r\n\r\n");
    if (end < 0) {
        r.state = buffer.size() > kMaxHeaderBytes ? HttpParse::TooLarge : HttpParse::NeedMore;
        return r;
    }
    if (end > kMaxHeaderBytes) {
        r.state = HttpParse::TooLarge;
        return r;
    }
    const QList<QByteArray> lines = buffer.left(end).split('\n');
    const QList<QByteArray> first = lines.first().trimmed().split(' ');
    if (first.size() != 3 || !first[2].startsWith("HTTP/1.")) {
        r.state = HttpParse::Bad;
        return r;
    }
    r.request.method = first[0];
    const QByteArray target = first[1];
    if (!target.startsWith('/')) {
        r.state = HttpParse::Bad;
        return r;
    }
    const int q = target.indexOf('?');
    r.request.path = QUrl::fromPercentEncoding(q < 0 ? target : target.left(q));
    if (q >= 0) r.request.query = QString::fromLatin1(target.mid(q + 1));
    for (int i = 1; i < lines.size(); ++i) {
        const QByteArray line = lines[i].trimmed();
        const int colon = line.indexOf(':');
        if (colon <= 0) {
            r.state = HttpParse::Bad;
            return r;
        }
        r.request.headers.insert(line.left(colon).trimmed().toLower(), line.mid(colon + 1).trimmed());
    }
    if (r.request.headers.contains("transfer-encoding")) {
        r.state = HttpParse::Bad;   // the dashboard never sends chunked bodies
        return r;
    }
    bool ok = true;
    const QByteArray cl = r.request.header("content-length");
    const qint64 length = cl.isEmpty() ? 0 : cl.toLongLong(&ok);
    if (!ok || length < 0) {
        r.state = HttpParse::Bad;
        return r;
    }
    if (length > kMaxBodyBytes) {
        r.state = HttpParse::TooLarge;
        return r;
    }
    if (buffer.size() < end + 4 + length) return r;   // NeedMore
    r.request.body = buffer.mid(end + 4, int(length));
    r.state = HttpParse::Done;
    return r;
}

QByteArray httpResponse(int status, const QByteArray& contentType, const QByteArray& body,
                        const QList<QPair<QByteArray, QByteArray>>& extraHeaders) {
    const char* reason = "OK";
    switch (status) {
    case 200: reason = "OK"; break;
    case 204: reason = "No Content"; break;
    case 301: reason = "Moved Permanently"; break;
    case 400: reason = "Bad Request"; break;
    case 401: reason = "Unauthorized"; break;
    case 403: reason = "Forbidden"; break;
    case 404: reason = "Not Found"; break;
    case 405: reason = "Method Not Allowed"; break;
    case 409: reason = "Conflict"; break;
    case 413: reason = "Payload Too Large"; break;
    case 429: reason = "Too Many Requests"; break;
    case 503: reason = "Service Unavailable"; break;
    default: reason = "Error"; break;
    }
    QByteArray out = "HTTP/1.1 " + QByteArray::number(status) + ' ' + reason + "\r\n";
    out += "Content-Length: " + QByteArray::number(body.size()) + "\r\n";
    if (!contentType.isEmpty()) out += "Content-Type: " + contentType + "\r\n";
    out += "Connection: close\r\n"
           "X-Content-Type-Options: nosniff\r\n"
           "X-Frame-Options: DENY\r\n"
           "Referrer-Policy: no-referrer\r\n"
           "Strict-Transport-Security: max-age=31536000\r\n"
           "Content-Security-Policy: default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; "
           "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'\r\n";
    for (const auto& [name, value] : extraHeaders) out += name + ": " + value + "\r\n";
    out += "\r\n";
    return out + body;
}
