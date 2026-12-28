#include "ChatE2ee.h"
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSettings>

namespace chate2ee {
namespace {

QString pinGroup(const QString& me) {
    // QSettings keys can't hold every character a user id might; ids are UUIDs,
    // but keep it safe anyway.
    return QStringLiteral("chat_pins_v1/") + QString::fromLatin1(me.toUtf8().toHex());
}

}  // namespace

bool isE2ee(const QString& content) {
    if (!content.startsWith('{')) return false;
    const QJsonDocument doc = QJsonDocument::fromJson(content.toUtf8());
    if (!doc.isObject()) return false;
    const QJsonObject o = doc.object();
    return o.value("v").isDouble() && o.value("v").toDouble() == 2 && o.value("pgp").isString();
}

QString formatFingerprint(const QString& fp) {
    static const QRegularExpression notHex(QStringLiteral("[^0-9A-F]"));
    const QString s = fp.toUpper().remove(notHex);
    QStringList groups;
    for (int i = 0; i < s.size(); i += 4) groups << s.mid(i, 4);
    return groups.join(' ');
}

QString pinnedFingerprint(const QString& me, const QString& userId) {
    if (me.isEmpty() || userId.isEmpty()) return {};
    QSettings s;
    s.beginGroup(pinGroup(me));
    return s.value(QString::fromLatin1(userId.toUtf8().toHex())).toString();
}

void pinRecipients(const QString& me, const QList<e2ee::PublicKey>& recipients) {
    if (me.isEmpty()) return;
    QSettings s;
    s.beginGroup(pinGroup(me));
    for (const auto& r : recipients)
        s.setValue(QString::fromLatin1(r.userId.toUtf8().toHex()), r.fingerprint);
}

Room prepareRoom(const QJsonArray& members, const QString& me, const e2ee::IdentityKey* myKey) {
    Room room;
    if (!myKey) { room.status = Status::NoKey; return room; }
    const QString myFp = myKey->fingerprint();
    for (const QJsonValue& v : members) {
        const QJsonObject m = v.toObject();
        const QString userId = m.value("user_id").toString();
        const QString handle = m.value("handle").toString().isEmpty() ? QStringLiteral("someone")
                                                                       : m.value("handle").toString();
        const QString armored = m.value("public_key").toString();
        if (armored.isEmpty()) { room.missing << handle; continue; }

        QString reason;
        auto key = e2ee::readPublicKey(armored.toUtf8(), m.value("fingerprint").toString(),
                                       m.value("handle").toString(), &reason);
        if (!key) { room.invalid << Invalid{handle, reason}; continue; }
        if (userId == me && key->fingerprint != myFp) {
            // The server's copy of my own key isn't the key I hold.
            room.invalid << Invalid{handle, QStringLiteral("the server has a different key for you")};
            continue;
        }
        key->userId = userId;
        key->handle = handle;
        const QString pinned = pinnedFingerprint(me, userId);
        if (!pinned.isEmpty() && pinned != key->fingerprint)
            room.changed << Changed{handle, userId, pinned, key->fingerprint};
        room.recipients << *key;
    }
    room.status = !room.invalid.isEmpty() ? Status::Invalid
                : !room.missing.isEmpty() ? Status::Missing
                : !room.changed.isEmpty() ? Status::Changed
                                          : Status::Ready;
    return room;
}

}  // namespace chate2ee
