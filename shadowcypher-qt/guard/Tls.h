#pragma once
#include <QSslCertificate>
#include <QSslKey>
#include <QString>
#include <QStringList>

// The dashboard's HTTPS certificate. There is no public name to get a
// certificate for on a home network, so the box makes its own the first
// time it starts: an ECDSA P-256 key and a self-signed certificate for
// shadowcypher.local and the box's addresses, good for ten years. The
// browser warns the first time; the fingerprint shown on the box's screen
// and in its log is how the owner checks it is talking to the box and not
// to someone in between.
struct TlsIdentity {
    QSslCertificate certificate;
    QSslKey         key;
    QString         fingerprint;   // SHA-256, "AB:CD:..."
};

// Loads key.pem and cert.pem from directory, or makes and saves them (the
// key readable by its owner only). names: DNS names and IP addresses for the
// certificate. Empty identity and error set on failure.
TlsIdentity loadOrCreateIdentity(const QString& directory, const QStringList& names, QString* error);

// Makes a new identity without saving it.
TlsIdentity createIdentity(const QStringList& names, QString* error);
