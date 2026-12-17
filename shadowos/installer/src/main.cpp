#include <QApplication>
#include <QFile>
#include <QFont>
#include <QMessageBox>
#include <unistd.h>
#include "Installer.h"

int main(int argc, char* argv[]) {
    QApplication app(argc, argv);
    app.setApplicationName("ShadowOS Installer");
    app.setApplicationVersion("2.0.0");
    app.setOrganizationName("ShadowCypher");
    // The Wayland app id; the desktop's window rule and the tests match on it.
    app.setDesktopFileName("shadowos-installer");

    QFont defaultFont("Outfit");
    defaultFont.setStyleHint(QFont::SansSerif);
    defaultFont.setPixelSize(13);
    app.setFont(defaultFont);

    if (geteuid() != 0) {
        QMessageBox::critical(nullptr, "Install ShadowOS",
            "The installer writes to disks, so it has to run as root.\n\n"
            "Start it from the application menu (Install ShadowOS) or with:\n    shadowos-install");
        return 1;
    }
    if (!QFile::exists("/etc/shadowos/live-iso")) {
        QMessageBox::critical(nullptr, "Install ShadowOS",
            "The installer runs from the ShadowOS live medium only. "
            "This system is already installed.");
        return 1;
    }

    Installer win;
    win.show();
    return app.exec();
}
