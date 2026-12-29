#pragma once
#include "Pgp.h"
#include <QJsonArray>
#include <QList>
#include <QString>
#include <QStringList>

// End-to-end encrypted DMs and team rooms, as the web app does them
// (www/js/chat-e2ee.js): each message is encrypted to every member's identity
// key, the sender's included, and signed by the sender.
//
// The server hands out the members' keys (GET /v1/chat/keys), so a dishonest
// server could hand out its own. Each member's fingerprint is remembered on
// this computer the first time it is seen, per signed-in account, and a change
// stops sending until the user has checked it and accepted it.
namespace chate2ee {

enum class Status {
    Ready,     // every member has a key that checks out and matches what this computer saw before
    Missing,   // someone has no key yet: messages can't be end-to-end encrypted
    Changed,   // someone's key differs from the one this computer saw before
    Invalid,   // a key the server sent doesn't check out
    NoKey,     // this computer doesn't have the user's own key unlocked
};

struct Changed { QString handle, userId, previous, current; };
struct Invalid { QString handle, reason; };

struct Room {
    Status status = Status::NoKey;
    QList<e2ee::PublicKey> recipients;
    QStringList missing;
    QList<Changed> changed;
    QList<Invalid> invalid;
};

// True for {"v":2,"pgp":"..."}.
bool isE2ee(const QString& content);

// "48F8 C09C 5C38 …": groups of four so two people can read it to each other.
QString formatFingerprint(const QString& fingerprint);

// Works out whether a room can be end-to-end encrypted now. `members` is the
// `members` array of GET /v1/chat/keys; `me` is the signed-in user's id.
Room prepareRoom(const QJsonArray& members, const QString& me, const e2ee::IdentityKey* myKey);

// Remembers the recipients' fingerprints as the ones to expect from now on.
void pinRecipients(const QString& me, const QList<e2ee::PublicKey>& recipients);

// The fingerprint pinned for `userId`, for the account `me`, or empty.
QString pinnedFingerprint(const QString& me, const QString& userId);

}  // namespace chate2ee
