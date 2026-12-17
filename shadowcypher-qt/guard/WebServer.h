#pragma once
#include "Http.h"
#include "Tls.h"
#include <QHostAddress>
#include <QObject>
#include <QPointer>

class Guard;
class DashboardAuth;
class QSslServer;
class QSslSocket;
class QTcpServer;
class QTcpSocket;

// The dashboard: HTTPS on port 443 (and port 80, which only sends people to
// 443). Everything but the sign-in page needs a session. Requests that
// change something must be JSON and carry an X-ShadowCypher header, which a
// page on another site cannot add, and the session cookie is SameSite=Strict:
// together they stop another site making the owner's browser act here.
class WebServer : public QObject {
    Q_OBJECT
public:
    WebServer(Guard* guard, DashboardAuth* auth, TlsIdentity identity, QObject* parent = nullptr);
    bool listen(const QHostAddress& address, quint16 httpsPort, quint16 httpPort);
    QString errorString() const { return m_error; }
    quint16 httpsPort() const;

    static constexpr int kMaxConnections = 64;
    static constexpr int kTimeoutMs = 15000;

private:
    void onHttps();
    void onHttp();
    void serve(QTcpSocket* sock, const HttpRequest& req);
    void api(QTcpSocket* sock, const HttpRequest& req);
    void reply(QTcpSocket* sock, int status, const QByteArray& type, const QByteArray& body,
               const QList<QPair<QByteArray, QByteArray>>& headers = {});
    void json(QTcpSocket* sock, int status, const QJsonObject& body,
              const QList<QPair<QByteArray, QByteArray>>& headers = {});
    void watch(QTcpSocket* sock, std::function<void(QTcpSocket*, const HttpRequest&)> handler);

    Guard*         m_guard;
    DashboardAuth* m_auth;
    TlsIdentity    m_identity;
    QSslServer*    m_https = nullptr;
    QTcpServer*    m_http = nullptr;
    int            m_open = 0;
    QString        m_error;
};
