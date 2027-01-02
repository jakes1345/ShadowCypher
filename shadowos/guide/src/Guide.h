#pragma once
#include <QLabel>
#include <QMainWindow>
#include <QProcess>
#include <QProgressBar>
#include <QPushButton>
#include <QStackedWidget>
#include <QTimer>
#include <QVBoxLayout>
#include <QVector>
#include "Keys.h"

class Guide : public QMainWindow {
    Q_OBJECT
public:
    explicit Guide(QWidget* parent = nullptr);
    ~Guide() override;

    int  pages() const { return m_stack->count(); }
    int  current() const { return m_stack->currentIndex(); }
    void goTo(int page);
    int  onlinePage() const { return m_internet; }
    bool closedByUser() const { return m_closed; }

protected:
    void closeEvent(QCloseEvent* event) override;
    void keyPressEvent(QKeyEvent* event) override;

private:
    QVBoxLayout* page(const QString& title, const QString& text);
    void addWelcome();
    void addOpening();
    void addWindows();
    void addInternet();
    void addModes();
    void addLast();

    QWidget* keyRow(const Key& key);
    void start(const QStringList& command, const QString& what);
    void askNetwork();
    void askTor();
    void connectTor(const QString& how);
    void showTor(const QString& state);
    void switchMode(const QString& mode, QLabel* said_in);
    void showMode();

    QStackedWidget* m_stack    = nullptr;
    QPushButton*    m_back     = nullptr;
    QPushButton*    m_next     = nullptr;
    QLabel*         m_progress = nullptr;
    QLabel*         m_trouble  = nullptr;

    QLabel*  m_network   = nullptr;
    int      m_internet  = -1;
    QTimer   m_ask;
    QProcess m_nmcli;

    // How it goes online where nothing leaves except through Tor.
    QLabel*       m_by_itself  = nullptr;
    QWidget*      m_private    = nullptr;
    QLabel*       m_tor        = nullptr;
    QProgressBar* m_tor_bar    = nullptr;
    QWidget*      m_ways       = nullptr;
    QLabel*       m_tor_said   = nullptr;
    QVector<QPushButton*> m_way_buttons;
    QProcess      m_tor_ask;
    QProcess      m_connect;

    struct ModeCard { QString mode; QLabel* state; QPushButton* button; };
    QVector<ModeCard> m_modes;
    QLabel*  m_mode_said = nullptr;
    QLabel*  m_said_in   = nullptr;   // the page the mode is switched from
    QProcess m_switch;

    bool m_closed = false;
};
