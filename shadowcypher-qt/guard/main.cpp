#include "Guard.h"
#include <QCommandLineParser>
#include <QCoreApplication>
#include <QSocketNotifier>
#include <csignal>
#include <sys/socket.h>
#include <unistd.h>

namespace {
int g_signalFd[2] = {-1, -1};
void onSignal(int) {
    // Only write() is safe here; the event loop does the rest.
    const char c = 1;
    [[maybe_unused]] const ssize_t n = ::write(g_signalFd[0], &c, 1);
}
}  // namespace

int main(int argc, char* argv[]) {
    QCoreApplication app(argc, argv);
    app.setOrganizationName(QStringLiteral("shadowcypher"));
    app.setApplicationName(QStringLiteral("shadowcypher-guard"));

    QCommandLineParser args;
    args.setApplicationDescription(QStringLiteral(
        "ShadowCypher Guard: DNS ad, tracker and malware blocking for the whole home network."));
    args.addHelpOption();
    const QCommandLineOption config(QStringLiteral("config"), QStringLiteral("Settings file (INI)."),
                                    QStringLiteral("path"), QStringLiteral("/etc/shadowcypher/guard.ini"));
    args.addOption(config);
    args.process(app);

    QString warning;
    GuardConfig cfg = GuardConfig::load(args.value(config), &warning);
    if (!warning.isEmpty()) qWarning("[guard] %s", qPrintable(warning));

    // Stop cleanly on the service manager's signal, so a list being saved is finished.
    if (::socketpair(AF_UNIX, SOCK_STREAM, 0, g_signalFd) == 0) {
        auto* notifier = new QSocketNotifier(g_signalFd[1], QSocketNotifier::Read, &app);
        QObject::connect(notifier, &QSocketNotifier::activated, &app, [] {
            char c = 0;
            [[maybe_unused]] const ssize_t n = ::read(g_signalFd[1], &c, 1);
            QCoreApplication::quit();
        });
        struct sigaction sa {};
        sa.sa_handler = onSignal;
        sigemptyset(&sa.sa_mask);
        sa.sa_flags = SA_RESTART;
        sigaction(SIGTERM, &sa, nullptr);
        sigaction(SIGINT, &sa, nullptr);
    }

    Guard guard(std::move(cfg));
    if (!guard.start()) {
        qCritical("[guard] %s", qPrintable(guard.errorString()));
        return 1;
    }
    return app.exec();
}
