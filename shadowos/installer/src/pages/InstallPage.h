#pragma once
#include <QLabel>
#include <QProcess>
#include <QProgressBar>
#include <QPushButton>
#include <QTextEdit>
#include <QWidget>
#include "../InstallState.h"

// Runs shadowos-install-to-disk and shows how far it is.
class InstallPage : public QWidget {
    Q_OBJECT
public:
    explicit InstallPage(InstallState* state, QWidget* parent = nullptr);
    void begin();
    bool running() const { return m_proc->state() != QProcess::NotRunning; }

signals:
    void finished(bool success, const QString& error);

private slots:
    void onReadyRead();
    void onFinished(int exitCode, QProcess::ExitStatus status);

private:
    void handleLine(const QString& line);
    void setProgress(int step, int percentOfStep);

    InstallState* m_state;
    QLabel*       m_status;
    QLabel*       m_stepCount;
    QProgressBar* m_progress;
    QPushButton*  m_detailsBtn;
    QTextEdit*    m_log;
    QProcess*     m_proc;
    QByteArray    m_buffer;
    QString       m_error;
    int           m_step  = 0;
    bool          m_done  = false;
};
