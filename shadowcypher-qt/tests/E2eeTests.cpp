// Interop tests for end-to-end encryption against the web app.
//
// tests/fixtures/web-e2ee.json was made by the web app's own code
// (www/js/identity.js, www/js/chat-e2ee.js, openpgp.js 6.3.2 and hash-wasm, in
// Chromium) with tests/interop/web-interop.mjs. These tests check that the
// desktop derives the same secrets, unlocks the same keys and opens the same
// messages. `e2ee_tests --write-interop <file>` writes what the desktop
// produces, for web-interop.mjs to open with the web app's code (the
// web_interop test).
#include <QtTest>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSettings>
#include <QStandardPaths>
#include "../src/crypto/ChatE2ee.h"
#include "../src/crypto/IdentityKdf.h"
#include "../src/crypto/Pgp.h"

#ifndef SC_FIXTURES_DIR
#error SC_FIXTURES_DIR must point at tests/fixtures
#endif

namespace {

QJsonObject fixtures() {
    static QJsonObject fx = [] {
        QFile f(QStringLiteral(SC_FIXTURES_DIR "/web-e2ee.json"));
        if (!f.open(QIODevice::ReadOnly)) qFatal("cannot read fixtures");
        return QJsonDocument::fromJson(f.readAll()).object();
    }();
    return fx;
}

QJsonObject account(const char* name) { return fixtures().value(QLatin1String(name)).toObject(); }

std::unique_ptr<e2ee::IdentityKey> unlockFixture(const char* name) {
    const QJsonObject a = account(name);
    QString err;
    auto k = e2ee::IdentityKey::unlock(a.value("encrypted_private_key").toString().toUtf8(),
                                       a.value("kek").toString().toUtf8(), &err);
    if (!k) qWarning() << "unlock" << name << err;
    return k;
}

QJsonObject member(const char* name) {
    const QJsonObject a = account(name);
    return QJsonObject{{"user_id", a.value("user_id")}, {"handle", a.value("handle")},
                       {"fingerprint", a.value("fingerprint")}, {"public_key", a.value("public_key")}};
}

e2ee::PublicKey publicKeyOf(const char* name) {
    const QJsonObject a = account(name);
    auto k = e2ee::readPublicKey(a.value("public_key").toString().toUtf8(), a.value("fingerprint").toString(),
                                 a.value("handle").toString());
    if (!k) qFatal("fixture key does not read");
    k->userId = a.value("user_id").toString();
    return *k;
}

}  // namespace

class E2eeTests : public QObject {
    Q_OBJECT
private slots:
    void initTestCase() {
        QStandardPaths::setTestModeEnabled(true);
        QCoreApplication::setOrganizationName("ShadowCypherTests");
        QCoreApplication::setApplicationName("e2ee_tests");
        QSettings().clear();
    }

    // ── Key derivation ─────────────────────────────────────────────────────

    void argon2idMatchesHashWasm() {
        const QJsonArray vectors = fixtures().value("argon2").toArray();
        QVERIFY(vectors.size() >= 3);
        for (const QJsonValue& v : vectors) {
            const QJsonObject o = v.toObject();
            const QByteArray out = identitykdf::argon2id(
                o.value("password").toString().toUtf8(), QByteArray::fromBase64(o.value("salt").toString().toLatin1()),
                o.value("m").toInt(), o.value("t").toInt(), o.value("p").toInt());
            QCOMPARE(QString::fromLatin1(out.toHex()), o.value("hex").toString());
        }
    }

    void derivesTheWebAppsSecrets() {
        for (const char* name : {"alice", "bob"}) {
            const QJsonObject a = account(name);
            QString err;
            const auto s = identitykdf::deriveSecrets(a.value("password").toString(), a.value("kdf").toObject(), &err);
            QVERIFY2(s.has_value(), qPrintable(err));
            QCOMPARE(QString::fromLatin1(s->loginSecret), a.value("loginSecret").toString());
            QCOMPARE(QString::fromLatin1(s->kek), a.value("kek").toString());
            QCOMPARE(s->loginSecret.size(), 43);
        }
    }

    void refusesWeakOrOddKdfParams() {
        const QJsonObject good = account("alice").value("kdf").toObject();
        QVERIFY(identitykdf::validateKdf(good).has_value());
        auto with = [&](const char* k, const QJsonValue& v) { QJsonObject o = good; o.insert(k, v); return o; };
        QVERIFY(!identitykdf::validateKdf(with("v", 0)));
        QVERIFY(!identitykdf::validateKdf(with("alg", "argon2i")));
        QVERIFY(!identitykdf::validateKdf(with("m", 1024)));
        QVERIFY(!identitykdf::validateKdf(with("m", 1 << 20)));
        QVERIFY(!identitykdf::validateKdf(with("t", 0)));
        QVERIFY(!identitykdf::validateKdf(with("p", 8)));
        QVERIFY(!identitykdf::validateKdf(with("m", 65536.5)));
        QVERIFY(!identitykdf::validateKdf(with("salt", "AAAA")));
        QVERIFY(!identitykdf::validateKdf(with("salt", "not base64!!")));
        QVERIFY(!identitykdf::deriveSecrets("pw", with("m", 1024)));
    }

    // ── Keys ───────────────────────────────────────────────────────────────

    void unlocksTheWebAppsKey() {
        auto alice = unlockFixture("alice");
        QVERIFY(alice);
        QCOMPARE(alice->fingerprint(), account("alice").value("fingerprint").toString());
        QString err;
        QVERIFY(!e2ee::IdentityKey::unlock(account("alice").value("encrypted_private_key").toString().toUtf8(),
                                           account("bob").value("kek").toString().toUtf8(), &err));
        QCOMPARE(err, QStringLiteral("your encryption key could not be unlocked with this password"));
    }

    void checksMemberKeysLikeTheWebApp() {
        const QJsonObject a = account("alice"), b = account("bob");
        QString why;
        auto ok = e2ee::readPublicKey(a.value("public_key").toString().toUtf8(), a.value("fingerprint").toString().toUpper(), "Alice", &why);
        QVERIFY2(ok, qPrintable(why));
        QCOMPARE(ok->fingerprint, a.value("fingerprint").toString());

        QVERIFY(!e2ee::readPublicKey(b.value("public_key").toString().toUtf8(), b.value("fingerprint").toString(), "alice", &why));
        QCOMPARE(why, QStringLiteral("key is not for @alice"));
        QVERIFY(!e2ee::readPublicKey(a.value("public_key").toString().toUtf8(), b.value("fingerprint").toString(), "alice", &why));
        QCOMPARE(why, QStringLiteral("fingerprint does not match the key"));
        QVERIFY(!e2ee::readPublicKey(a.value("encrypted_private_key").toString().toUtf8(), {}, "alice", &why));
        QCOMPARE(why, QStringLiteral("not a public key"));
        QVERIFY(!e2ee::readPublicKey("garbage", {}, "alice", &why));
        QVERIFY(!e2ee::readPublicKey((a.value("public_key").toString() + b.value("public_key").toString()).toUtf8(), {}, {}, &why));
        QCOMPARE(why, QStringLiteral("not a single key"));
    }

    // ── Web app → desktop ──────────────────────────────────────────────────

    void readsAWebChatMessage() {
        const QJsonObject chat = fixtures().value("chat").toObject();
        const QString content = chat.value("content").toString();
        QVERIFY(chate2ee::isE2ee(content));
        const e2ee::PublicKey alicePub = publicKeyOf("alice");
        for (const char* reader : {"bob", "alice"}) {   // the recipient, and the sender's own copy
            auto key = unlockFixture(reader);
            QVERIFY(key);
            QString err;
            const auto out = key->decryptChat(content, &alicePub, &err);
            QVERIFY2(out, qPrintable(err));
            QCOMPARE(out->text, chat.value("web_text").toString());
            QCOMPARE(out->verified, e2ee::Verified::Yes);
            QVERIFY(chat.value("web_verified").toBool());
        }
        // Without the sender's key the text still opens, unverified.
        auto bob = unlockFixture("bob");
        QCOMPARE(bob->decryptChat(content, nullptr)->verified, e2ee::Verified::Unknown);
    }

    void flagsAMessageNotSignedByTheClaimedSender() {
        // Bob's message presented as Alice's: the web app says verified=false, so must we.
        const QJsonObject forged = fixtures().value("chatFromBob").toObject();
        QCOMPARE(forged.value("web_verified_as_alice").toBool(true), false);
        auto alice = unlockFixture("alice");
        const e2ee::PublicKey alicePub = publicKeyOf("alice"), bobPub = publicKeyOf("bob");
        const auto asAlice = alice->decryptChat(forged.value("content").toString(), &alicePub);
        QVERIFY(asAlice);
        QCOMPARE(asAlice->text, QStringLiteral("from bob"));
        QCOMPARE(asAlice->verified, e2ee::Verified::No);
        QCOMPARE(alice->decryptChat(forged.value("content").toString(), &bobPub)->verified, e2ee::Verified::Yes);
    }

    void refusesDamagedOrForeignMessages() {
        const QString content = fixtures().value("chat").toObject().value("content").toString();
        QJsonObject env = QJsonDocument::fromJson(content.toUtf8()).object();
        QByteArray bin = QByteArray::fromBase64(env.value("pgp").toString().toLatin1());
        bin[bin.size() - 5] = static_cast<char>(bin[bin.size() - 5] ^ 0x01);
        env["pgp"] = QString::fromLatin1(bin.toBase64());
        auto bob = unlockFixture("bob");
        QVERIFY(!bob->decryptChat(QString::fromUtf8(QJsonDocument(env).toJson()), nullptr));
        QVERIFY(!bob->decryptChat(R"({"v":2,"pgp":"!!"})", nullptr));
        QVERIFY(!bob->decryptChat("plain text", nullptr));
        // Mail sealed to Alice is not Bob's to open.
        QVERIFY(!bob->openMail(fixtures().value("mail").toObject().value("body_pgp").toString()));
    }

    void opensSealedMail() {
        const QJsonObject mail = fixtures().value("mail").toObject();
        auto alice = unlockFixture("alice");
        QString err;
        const auto body = alice->openMail(mail.value("body_pgp").toString(), &err);
        QVERIFY2(body, qPrintable(err));
        QCOMPARE(body->text.value_or("?"), mail.value("opened").toObject().value("text").toString());
        QCOMPARE(body->html.value_or("?"), mail.value("opened").toObject().value("html").toString());
    }

    void opensASealedDriveFile() {
        const QJsonObject drive = fixtures().value("drive").toObject();
        auto alice = unlockFixture("alice");
        const auto opened = alice->decrypt(QByteArray::fromBase64(drive.value("pgp_b64").toString().toLatin1()), nullptr);
        QVERIFY(opened);
        QCOMPARE(opened->data, QByteArray::fromBase64(drive.value("plain_b64").toString().toLatin1()));
    }

    // ── Desktop → desktop ──────────────────────────────────────────────────

    void roundTripsItsOwnMessages() {
        auto alice = unlockFixture("alice"), bob = unlockFixture("bob");
        const QList<e2ee::PublicKey> to{publicKeyOf("alice"), publicKeyOf("bob")};
        const QString text = QStringLiteral("multi\nline ✓");
        QString err;
        const auto content = alice->encryptChat(text, to, &err);
        QVERIFY2(content, qPrintable(err));
        QVERIFY(chate2ee::isE2ee(*content));
        const e2ee::PublicKey alicePub = publicKeyOf("alice");
        const auto out = bob->decryptChat(*content, &alicePub);
        QVERIFY(out);
        QCOMPARE(out->text, text);
        QCOMPARE(out->verified, e2ee::Verified::Yes);

        const auto sealed = bob->encryptToSelf(QByteArray("file bytes\0\x01", 12));
        QVERIFY(sealed);
        QCOMPARE(bob->decrypt(*sealed, nullptr)->data, QByteArray("file bytes\0\x01", 12));
        QVERIFY(!alice->decrypt(*sealed, nullptr));
    }

    // ── Rooms and pins ─────────────────────────────────────────────────────

    void preparesRoomsAndPinsFingerprints() {
        QSettings().clear();
        auto alice = unlockFixture("alice");
        const QJsonArray members{member("alice"), member("bob")};

        QCOMPARE(chate2ee::prepareRoom(members, "u-alice", nullptr).status, chate2ee::Status::NoKey);
        auto room = chate2ee::prepareRoom(members, "u-alice", alice.get());
        QCOMPARE(room.status, chate2ee::Status::Ready);
        QCOMPARE(room.recipients.size(), 2);
        chate2ee::pinRecipients("u-alice", room.recipients);
        QCOMPARE(chate2ee::pinnedFingerprint("u-alice", "u-bob"), account("bob").value("fingerprint").toString());
        QVERIFY(chate2ee::pinnedFingerprint("u-other-account", "u-bob").isEmpty());

        // Bob's key "changes": the server now hands out a different key for him.
        chate2ee::pinRecipients("u-alice", {e2ee::PublicKey{"u-bob", "bob", "00112233445566778899aabbccddeeff00112233", {}}});
        room = chate2ee::prepareRoom(members, "u-alice", alice.get());
        QCOMPARE(room.status, chate2ee::Status::Changed);
        QCOMPARE(room.changed.size(), 1);
        QCOMPARE(room.changed[0].handle, QStringLiteral("bob"));
        QCOMPARE(room.changed[0].current, account("bob").value("fingerprint").toString());
        chate2ee::pinRecipients("u-alice", room.recipients);   // "I checked it: use the new key"
        QCOMPARE(chate2ee::prepareRoom(members, "u-alice", alice.get()).status, chate2ee::Status::Ready);

        // Someone without a key.
        QJsonObject noKey = member("bob");
        noKey.remove("public_key");
        room = chate2ee::prepareRoom(QJsonArray{member("alice"), noKey}, "u-alice", alice.get());
        QCOMPARE(room.status, chate2ee::Status::Missing);
        QCOMPARE(room.missing, QStringList{"bob"});

        // The server's copy of my key isn't mine.
        QJsonObject fakeMe = member("bob");
        fakeMe["user_id"] = "u-alice";
        fakeMe["handle"] = "bob";
        room = chate2ee::prepareRoom(QJsonArray{fakeMe, member("bob")}, "u-alice", alice.get());
        QCOMPARE(room.status, chate2ee::Status::Invalid);
        QCOMPARE(room.invalid[0].reason, QStringLiteral("the server has a different key for you"));

        // A key the server says is Bob's but was issued for someone else.
        QJsonObject swapped = member("alice");
        swapped["user_id"] = "u-bob";
        swapped["handle"] = "bob";
        room = chate2ee::prepareRoom(QJsonArray{member("alice"), swapped}, "u-alice", alice.get());
        QCOMPARE(room.status, chate2ee::Status::Invalid);
        QCOMPARE(room.invalid[0].reason, QStringLiteral("key is not for @bob"));
    }

    void recognisesEnvelopes() {
        QVERIFY(!chate2ee::isE2ee("plain text"));
        QVERIFY(!chate2ee::isE2ee(R"({"v":1,"ct":"QUJD","nonce":"QUJD"})"));
        QVERIFY(!chate2ee::isE2ee("{not json"));
        QVERIFY(chate2ee::isE2ee(R"({"v":2,"pgp":"wcBMA0xvc2VkIG1lc3NhZ2U="})"));
    }

    void formatsFingerprints() {
        QCOMPARE(chate2ee::formatFingerprint("48f8c09c5c380c1a"), QStringLiteral("48F8 C09C 5C38 0C1A"));
    }
};

// What the desktop produces, for the web app's code to open (web-interop.mjs check).
static int writeInterop(const QString& path) {
    auto alice = unlockFixture("alice");
    auto bob = unlockFixture("bob");
    if (!alice || !bob) return 1;
    const QString text = QStringLiteral("Written on the desktop ✓\nsecond line — ünï");
    const auto chat = alice->encryptChat(text, {publicKeyOf("alice"), publicKeyOf("bob")});
    const QByteArray file("desktop drive file \x00\x01\x02\xff", 24);
    const auto drive = bob->encryptToSelf(file);
    if (!chat || !drive) return 1;
    const QJsonObject b = account("bob");
    const QJsonObject out{
        {"reader", QJsonObject{{"user_id", b.value("user_id")}, {"password", b.value("password")},
                               {"kdf", b.value("kdf")}, {"encrypted_private_key", b.value("encrypted_private_key")}}},
        {"sender_public_key", account("alice").value("public_key")},
        {"members", QJsonArray{member("alice"), member("bob")}},
        {"chat", *chat},
        {"drive_pgp_b64", QString::fromLatin1(drive->toBase64())},
        {"expect", QJsonObject{{"chat_text", text}, {"drive_b64", QString::fromLatin1(file.toBase64())}}},
    };
    QFile f(path);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate)) return 1;
    f.write(QJsonDocument(out).toJson());
    return 0;
}

int main(int argc, char** argv) {
    QCoreApplication app(argc, argv);
    if (argc == 3 && QByteArray(argv[1]) == "--write-interop") return writeInterop(QString::fromLocal8Bit(argv[2]));
    E2eeTests t;
    return QTest::qExec(&t, argc, argv);
}

#include "E2eeTests.moc"
