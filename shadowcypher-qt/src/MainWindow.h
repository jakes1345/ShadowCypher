#pragma once
#include <QMainWindow>
#include <QStackedWidget>
#include <QListWidget>
#include <QPushButton>
#include <QLabel>
#include <QProcess>
#include <functional>
#include "ipc/IpcClient.h"

class MainWindow : public QMainWindow {
    Q_OBJECT
public:
    explicit MainWindow(QWidget* parent = nullptr);

private slots:
    void onNavChanged(int row);
    void onIpcConnected();
    void onIpcDisconnected();
    void openSignIn();
    void fillAccountPages();

private:
    IpcClient*     m_ipc;
    QStackedWidget* m_stack;
    QListWidget*   m_nav;
    QLabel*        m_connectionDot;
    QProcess*      m_daemonProcess = nullptr;

    void buildSidebar(QWidget* parent);
    void buildPages();
    void applyWindowStyle();

    // Mail, Drive, Calendar and Chat need an account. Signed out, each shows a
    // "sign in" prompt; the real page is made once there is a key.
    struct AccountPage { QStackedWidget* holder; std::function<QWidget*()> make; };
    QList<AccountPage> m_accountPages;
    QWidget* accountPage(const QString& name, std::function<QWidget*()> make);

    struct NavItem { QString icon; QString label; };
    static constexpr int PAGE_DASHBOARD     = 0;
    static constexpr int PAGE_GUARDIAN      = 1;
    static constexpr int PAGE_NETWORK       = 2;
    static constexpr int PAGE_THREAT        = 3;
    static constexpr int PAGE_OSINT         = 4;
    static constexpr int PAGE_VULN          = 5;
    static constexpr int PAGE_COUNTER_INTEL = 6;
    static constexpr int PAGE_ARSENAL       = 7;
    static constexpr int PAGE_AI            = 8;
    static constexpr int PAGE_SHADOWSCRIPT  = 9;
    static constexpr int PAGE_CHAT          = 10;
    static constexpr int PAGE_GHOST         = 11;
    static constexpr int PAGE_MAIL          = 12;
    static constexpr int PAGE_CVE_FEED      = 13;
    static constexpr int PAGE_SETTINGS      = 14;
};
