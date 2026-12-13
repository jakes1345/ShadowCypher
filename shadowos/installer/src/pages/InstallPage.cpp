#include "InstallPage.h"
#include "../DiskUtil.h"
#include "../theme.h"
#include "../ui.h"
#include <QRegularExpression>
#include <QScrollBar>
#include <QVBoxLayout>

// How much of the whole each of the backend's nine steps takes, in percent:
// checking the medium, partitioning, formatting, copying, setting up, the boot
// image, the boot loader, the package keys, finishing. Copying and the boot
// image are nearly all of it.
static const int STEP_WEIGHT[] = {5, 1, 3, 50, 3, 26, 5, 6, 1};
static const int STEP_COUNT = sizeof(STEP_WEIGHT) / sizeof(STEP_WEIGHT[0]);

InstallPage::InstallPage(InstallState* state, QWidget* parent)
    : QWidget(parent), m_state(state)
{
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(48, 40, 48, 40);
    lay->setSpacing(16);

    Ui::addHeader(lay, "INSTALLING", "Installing ShadowOS",
        "This takes a few minutes. Keep the computer on and the installation medium in place.");

    m_status = new QLabel("Starting…");
    m_status->setWordWrap(true);
    m_status->setStyleSheet("font-size:15px;font-weight:700;color:#E6EDF3;");
    m_stepCount = new QLabel("");
    m_stepCount->setStyleSheet(QString("font-size:11px;color:%1;").arg(Theme::TEXT_SEC));

    m_progress = new QProgressBar;
    m_progress->setRange(0, 100);
    m_progress->setValue(0);
    m_progress->setTextVisible(false);
    m_progress->setFixedHeight(8);
    m_progress->setStyleSheet(QString(
        "QProgressBar { background:%1; border:none; border-radius:4px; }"
        "QProgressBar::chunk { background:%2; border-radius:4px; }"
    ).arg(Theme::BG_CARD, Theme::ACCENT));

    m_detailsBtn = new QPushButton("Show details");
    m_detailsBtn->setCheckable(true);
    m_detailsBtn->setCursor(Qt::PointingHandCursor);
    m_detailsBtn->setStyleSheet(QString(
        "QPushButton { background:transparent; border:none; color:%1; font-size:11px;"
        " text-align:left; padding:0; }"
        "QPushButton:hover { color:%2; }"
    ).arg(Theme::TEXT_SEC, Theme::ACCENT));

    m_log = new QTextEdit;
    m_log->setReadOnly(true);
    m_log->setVisible(false);
    m_log->setMinimumHeight(180);
    m_log->setLineWrapMode(QTextEdit::NoWrap);
    m_log->setStyleSheet(QString(
        "QTextEdit { background:%1; border:1px solid %2; border-radius:8px;"
        " font-family:'JetBrains Mono',monospace; font-size:11px; color:%3; padding:8px; }"
    ).arg(Theme::BG_SURFACE, Theme::BORDER_DIM, Theme::TEXT_SEC));
    connect(m_detailsBtn, &QPushButton::toggled, this, [this](bool on) {
        m_log->setVisible(on);
        m_detailsBtn->setText(on ? "Hide details" : "Show details");
    });

    lay->addSpacing(8);
    lay->addWidget(m_status);
    lay->addWidget(m_progress);
    lay->addWidget(m_stepCount);
    lay->addSpacing(8);
    lay->addWidget(m_detailsBtn);
    lay->addWidget(m_log, 1);
    lay->addStretch();

    m_proc = new QProcess(this);
    m_proc->setProcessChannelMode(QProcess::MergedChannels);
    connect(m_proc, &QProcess::readyRead, this, &InstallPage::onReadyRead);
    connect(m_proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &InstallPage::onFinished);
    connect(m_proc, &QProcess::errorOccurred, this, [this](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart) {
            emit finished(false, QString("%1 could not be started.").arg(DiskUtil::backend()));
        }
    });
}

void InstallPage::begin() {
    QStringList args{
        "--disk", m_state->disk,
        "--username", m_state->username,
        "--hostname", m_state->hostname,
        "--timezone", m_state->timezone,
        "--locale", m_state->locale,
        "--keyboard", m_state->keyboardArg(),
        "--yes", "--secrets-stdin",
    };
    if (m_state->encrypt) args << "--encrypt";

    m_proc->start(DiskUtil::backend(), args);

    // The passwords go to the backend on its standard input, never on its
    // command line, where any program on the system could read them.
    QByteArray secrets = "user-password=" + m_state->password.toUtf8() + "\n";
    if (m_state->encrypt) {
        secrets += "disk-passphrase=" + m_state->diskPassphrase.toUtf8() + "\n";
    }
    m_proc->write(secrets);
    m_proc->closeWriteChannel();
    secrets.fill('\0');
    Ui::forget(m_state->password);
    Ui::forget(m_state->diskPassphrase);
}

void InstallPage::onReadyRead() {
    m_buffer += m_proc->readAll();
    int nl;
    while ((nl = m_buffer.indexOf('\n')) >= 0) {
        const QString line = QString::fromUtf8(m_buffer.left(nl)).remove('\r');
        m_buffer.remove(0, nl + 1);
        handleLine(line);
    }
}

void InstallPage::setProgress(int step, int percentOfStep) {
    int before = 0;
    for (int i = 0; i < step - 1 && i < STEP_COUNT; ++i) before += STEP_WEIGHT[i];
    const int weight = (step >= 1 && step <= STEP_COUNT) ? STEP_WEIGHT[step - 1] : 0;
    m_progress->setValue(qBound(0, before + weight * percentOfStep / 100, 100));
}

void InstallPage::handleLine(const QString& line) {
    static const QRegularExpression stepLine(R"(^::step (\d+)/(\d+) (.+)$)");
    static const QRegularExpression percentLine(R"(^::percent (\d+)$)");

    if (const auto m = stepLine.match(line); m.hasMatch()) {
        m_step = m.captured(1).toInt();
        m_status->setText(m.captured(3));
        m_stepCount->setText(QString("Step %1 of %2").arg(m.captured(1), m.captured(2)));
        setProgress(m_step, 0);
        m_log->append(QString("<span style='color:%1;font-weight:700;'>%2</span>")
                      .arg(Theme::ACCENT, m.captured(3).toHtmlEscaped()));
    } else if (const auto p = percentLine.match(line); p.hasMatch()) {
        setProgress(m_step, p.captured(1).toInt());
    } else if (line.startsWith("::error ")) {
        m_error = line.mid(8);
        m_log->append(QString("<span style='color:%1;'>%2</span>")
                      .arg(Theme::DANGER, m_error.toHtmlEscaped()));
    } else if (line == "::done") {
        m_done = true;
        m_progress->setValue(100);
    } else if (!line.trimmed().isEmpty()) {
        m_log->append(line.toHtmlEscaped());
    }
    m_log->verticalScrollBar()->setValue(m_log->verticalScrollBar()->maximum());
}

void InstallPage::onFinished(int exitCode, QProcess::ExitStatus status) {
    onReadyRead();
    if (!m_buffer.isEmpty()) {
        handleLine(QString::fromUtf8(m_buffer));
        m_buffer.clear();
    }
    const bool ok = status == QProcess::NormalExit && exitCode == 0 && m_done;
    if (!ok && m_error.isEmpty()) {
        m_error = status == QProcess::CrashExit
            ? "The installation program stopped unexpectedly."
            : "The installation did not finish.";
    }
    emit finished(ok, ok ? QString() : m_error);
}
