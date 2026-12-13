#pragma once
#include <QString>

// Everything the pages collect, handed to shadowos-install-to-disk at the end.
struct InstallState {
    QString disk;                       // /dev/sda
    QString diskLabel;                  // "Samsung SSD 870 — 500 GB"
    bool    encrypt  = true;
    QString diskPassphrase;
    QString username = "shadow";
    QString password;
    QString hostname = "shadowos";
    QString timezone = "UTC";
    QString locale   = "en_US.UTF-8";
    QString kbLayout = "us";            // XKB layout
    QString kbVariant;                  // XKB variant, empty for the default
    QString kbLabel  = "English (US)";

    QString keyboardArg() const {
        return kbVariant.isEmpty() ? kbLayout : kbLayout + ":" + kbVariant;
    }
};
