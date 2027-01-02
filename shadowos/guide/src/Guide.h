#pragma once
#include <QLabel>
#include <QMainWindow>
#include <QProcess>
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
    void goTo(int page);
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
    void switchMode(const QString& mode);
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

    struct ModeCard { QString mode; QLabel* state; QPushButton* button; };
    QVector<ModeCard> m_modes;
    QLabel*  m_mode_said = nullptr;
    QProcess m_switch;

    bool m_closed = false;
};
