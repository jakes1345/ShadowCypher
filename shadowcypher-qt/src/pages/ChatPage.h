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
#include "../crypto/ChatE2ee.h"
#include <QHash>
#include <functional>

// Room chat over the API's WebSocket (/v1/chat/ws), read and written exactly as
// the web app does it, so the two read each other:
//   - DMs and team rooms are end-to-end encrypted to every member's identity key
//     and signed by the sender (crypto/ChatE2ee.h); the key is unlocked with the
//     account password once per session (crypto/IdentitySession.h).
//   - Open rooms can use a password shared by the people in them (chat/ChatCrypto.h);
//     without one, the page says plainly that messages are not end-to-end encrypted.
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
    void showCryptoInfo();

private:
    IpcClient*   m_ipc;
    QWebSocket*  m_socket;

    // Top bar
    QLineEdit*   m_roomInput;
    QPushButton* m_joinBtn;
    QPushButton* m_torBtn;
    QLabel*      m_connDot;
    QPushButton* m_encBtn;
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

    // End-to-end encryption for the current room.
    enum class Mode { Open, Loading, E2ee, Missing, Changed, Invalid, NoKey };
    Mode            m_mode = Mode::Loading;
    chate2ee::Room  m_room;
    int             m_roomGen = 0;          // drops replies for a room we left
    QHash<QString, std::optional<e2ee::PublicKey>> m_senderKeys;   // by handle; nullopt = none found
    int     m_statusReqId = -1;

    void buildUi();
    void connectWebSocket();
    void clearBubbles();
    QWidget* appendBubble(const QString& sender, const QString& content, bool isSelf);
    void addBubbleWarning(QWidget* bubble, const QString& text);
    void loadRoomCrypto();
    void showE2eeMessage(const QJsonObject& m, const QString& label, bool isSelf);
    void lookupSenderKey(const QString& handle, std::function<void()> then);
    void scrollToBottom();
    void updateBubbleWidths();
    void applyProxy();
    void updateEncryptionUi();
    void showMessage(const QJsonObject& m);
};
