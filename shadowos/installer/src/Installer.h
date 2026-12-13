#pragma once
#include <QListWidget>
#include <QMainWindow>
#include <QPushButton>
#include <QStackedWidget>
#include "InstallState.h"
#include "pages/DiskPage.h"
#include "pages/EncryptPage.h"
#include "pages/FinishPage.h"
#include "pages/InstallPage.h"
#include "pages/RegionPage.h"
#include "pages/SummaryPage.h"
#include "pages/UserPage.h"
#include "pages/WelcomePage.h"

class Installer : public QMainWindow {
    Q_OBJECT
public:
    explicit Installer(QWidget* parent = nullptr);

protected:
    void closeEvent(QCloseEvent* event) override;
    void keyPressEvent(QKeyEvent* event) override;

private slots:
    void next();
    void back();
    void onInstallFinished(bool success, const QString& error);

private:
    enum Page { Welcome, Region, Disk, Encrypt, User, Summary, Install, PageCount };

    void     goTo(int index);
    bool     validateCurrent();
    void     saveCurrent();
    void     addPage(QWidget* page);
    QWidget* buildSidebar();

    InstallState    m_state;
    QStackedWidget* m_stack;
    QPushButton*    m_btnBack;
    QPushButton*    m_btnNext;
    QListWidget*    m_steps;
    QWidget*        m_navBar;

    WelcomePage* m_welcome;
    RegionPage*  m_region;
    DiskPage*    m_disk;
    EncryptPage* m_encrypt;
    UserPage*    m_user;
    SummaryPage* m_summary;
    InstallPage* m_install;

    int  m_current   = 0;
    bool m_encrypted = false;
};
