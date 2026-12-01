#include "PwnedPasswords.h"
#include <QCryptographicHash>
#include <QList>
#include <QLocale>

namespace shadow::PwnedPasswords {

Split split(const QString& password) {
    const QString hex = QString::fromLatin1(
        QCryptographicHash::hash(password.toUtf8(), QCryptographicHash::Sha1).toHex()).toUpper();
    return {hex.left(5), hex.mid(5)};
}

QUrl rangeUrl(const QString& prefix) {
    return QUrl(QStringLiteral("https://api.pwnedpasswords.com/range/") + prefix);
}

qint64 count(const QString& suffix, const QByteArray& response) {
    const QByteArray want = suffix.toUpper().toLatin1();
    for (QByteArray line : response.split('\n')) {
        line = line.trimmed();
        const int colon = line.indexOf(':');
        if (colon < 0) continue;
        if (line.left(colon).toUpper() == want) return line.mid(colon + 1).toLongLong();
    }
    return 0;
}

QString verdict(qint64 n) {
    if (n <= 0)
        return QStringLiteral("Not found in any known breach. That does not make it strong: use a different, "
                              "long password for each account, kept in a password manager.");
    return QStringLiteral("Found %1 times in leaked password lists. Attackers try these first, on every site. "
                          "Change it everywhere you use it, and turn on two-step sign-in where you can.")
        .arg(QLocale().toString(n));
}

}  // namespace shadow::PwnedPasswords
