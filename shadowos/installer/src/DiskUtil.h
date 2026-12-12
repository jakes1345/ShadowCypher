#pragma once
#include <QString>
#include <QVector>

struct DiskInfo {
    QString path;       // /dev/sda
    qint64  bytes = 0;
    QString model;      // Samsung SSD 870
    QString transport;  // sata, nvme, usb
    bool    removable = false;
    QString problem;    // why it cannot be installed to; empty if it can

    QString sizeText() const;
    QString name() const;       // "Samsung SSD 870", or "NVME disk" for one without a model
    QString label() const;      // "Samsung SSD 870 — 500 GB"
};

namespace DiskUtil {
    // The program that does the installing. SHADOWOS_INSTALL_BACKEND overrides
    // the path, for trying a changed script without rebuilding the image.
    QString backend();

    // Asks the backend, so the list and the reasons are the ones it will act on.
    QVector<DiskInfo> listDisks(QString* error = nullptr);
}
