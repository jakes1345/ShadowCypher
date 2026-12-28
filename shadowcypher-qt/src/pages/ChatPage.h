#pragma once
#include <QWidget>
#include <QWebSocket>
#include <QLineEdit>
#include <QPushButton>
#include <QLabel>
#include <QScrollArea>
#include <QVBoxLayout>
#include <QFrame>
#include "../ipc/IpcClient.h"

// Room chat over the API's WebSocket (/v1/chat/ws). With a room password set,
// messages are encrypted exactly as the web app does it (see chat/ChatCrypto.h),
// so the two read each other. Without one, the page says plainly that messages
// are not end-to-end encrypted.
class ChatPage : public QWidget {
    Q_OBJECT
public:
    explicit ChatPage(IpcClient* ipc, QWidget* parent = nullptr);

protected:
    void resizeEvent(QResizeEvent* event) override;

private slots:
    void joinRoom();
    void sendMessage();
    void onWsConnected();
    void onWsDisconnected();
    void onWsError(QAbstractSocket::SocketError error);
    void onTextMessageReceived(const QString& message);
    void onIpcResult(int id, QJsonObject result);
    void toggleTor();
    void scheduleReconnect();
    void toggleRoomKey();

private:
    IpcClient*   m_ipc;
    QWebSocket*  m_socket;

    // Top bar
    QLineEdit*   m_roomInput;
    QPushButton* m_joinBtn;
    QPushButton* m_torBtn;
    QLabel*      m_connDot;
    QLabel*      m_encLabel;
    QLabel*      m_encNotice;
    QLineEdit*   m_passInput;
    QPushButton* m_unlockBtn;

    // Message area
    QScrollArea* m_scrollArea;
    QWidget*     m_bubblesWidget;
    QVBoxLayout* m_bubblesLayout;

    // Bottom bar
    QLineEdit*   m_msgInput;
    QPushButton* m_sendBtn;

    QString m_currentRoom;
    QString m_apiKey;
    QString m_serverUrl;
    QString m_myUserId;
    QByteArray m_roomKey;     // in memory only, never saved
    bool    m_everConnected = false;
    bool    m_torEnabled  = false;
    bool    m_reconnecting = false;
    int     m_statusReqId = -1;

    void buildUi();
    void connectWebSocket();
    void clearBubbles();
    void appendBubble(const QString& sender, const QString& content, bool isSelf);
    void scrollToBottom();
    void updateBubbleWidths();
    void applyProxy();
    void updateEncryptionUi();
    void showMessage(const QJsonObject& m);
};
