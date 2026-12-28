#include "../src/chat/ChatCrypto.h"
#include <QTest>

// The expected values come from the web app's code (WebCrypto, www/js/app.js
// chatDeriveVaultKey / chatEncrypt) run with the same password and nonce, so
// a message sent from either side opens on the other.
class ChatCryptoTests : public QObject {
    Q_OBJECT
private slots:
    void keyMatchesWebApp() {
        QCOMPARE(chatcrypto::deriveKey("correct horse").toHex(),
                 QByteArray("d9d68bcd2313ed986cc77c5121016771703143c82cb871c8b7151689d2c5fadf"));
        QVERIFY(chatcrypto::deriveKey("").isEmpty());
    }

    void encryptMatchesWebApp() {
        const QByteArray key = chatcrypto::deriveKey("correct horse");
        const QByteArray nonce = QByteArray::fromHex("0102030405060708090a0b0c");
        const auto env = chatcrypto::encrypt(key, QString::fromUtf8("hello from the web ✓"), nonce);
        QVERIFY(env.has_value());
        QCOMPARE(*env, QString(R"({"ct":"S5enBiRr19pvTQUmtscQSYXaqlV3WMzCP7Nm/eJCLK+UV4JEpeQ=","nonce":"AQIDBAUGBwgJCgsM","v":1})"));
    }

    void decryptsWebAppMessage() {
        const QByteArray key = chatcrypto::deriveKey("correct horse");
        const QString web = R"({"v":1,"ct":"S5enBiRr19pvTQUmtscQSYXaqlV3WMzCP7Nm/eJCLK+UV4JEpeQ=","nonce":"AQIDBAUGBwgJCgsM"})";
        QVERIFY(chatcrypto::isEncrypted(web));
        QCOMPARE(chatcrypto::decrypt(key, web).value_or("FAILED"), QString::fromUtf8("hello from the web ✓"));
    }

    void recognisesEndToEndEnvelopes() {
        // What the web app sends in a DM or team room (www/js/chat-e2ee.js).
        const QString e2ee = R"({"v":2,"pgp":"wcBMA0xvc2VkIG1lc3NhZ2U="})";
        QVERIFY(chatcrypto::isIdentityEncrypted(e2ee));
        QVERIFY(!chatcrypto::isEncrypted(e2ee));
        QVERIFY(!chatcrypto::decrypt(chatcrypto::deriveKey("correct horse"), e2ee).has_value());
        QVERIFY(!chatcrypto::isIdentityEncrypted("plain text"));
        QVERIFY(!chatcrypto::isIdentityEncrypted(R"({"v":1,"ct":"QUJD","nonce":"QUJD"})"));
        QVERIFY(!chatcrypto::isIdentityEncrypted(R"({"v":2,"pgp":""})"));
    }
    void wrongPasswordOrDamageFails() {
        const QString web = R"({"v":1,"ct":"S5enBiRr19pvTQUmtscQSYXaqlV3WMzCP7Nm/eJCLK+UV4JEpeQ=","nonce":"AQIDBAUGBwgJCgsM"})";
        QVERIFY(!chatcrypto::decrypt(chatcrypto::deriveKey("wrong"), web).has_value());
        QString damaged = web;
        damaged.replace("S5en", "S5eo");
        QVERIFY(!chatcrypto::decrypt(chatcrypto::deriveKey("correct horse"), damaged).has_value());
    }

    void roundTripAndPlaintext() {
        const QByteArray key = chatcrypto::deriveKey("pw");
        const auto a = chatcrypto::encrypt(key, "same text");
        const auto b = chatcrypto::encrypt(key, "same text");
        QVERIFY(a && b);
        QVERIFY(*a != *b);   // fresh nonce each time
        QCOMPARE(chatcrypto::decrypt(key, *a).value_or(""), QString("same text"));
        QVERIFY(!chatcrypto::isEncrypted("just a plain message"));
        QVERIFY(!chatcrypto::encrypt(QByteArray(), "x").has_value());   // no key: no fallback to plaintext
    }
};

QTEST_GUILESS_MAIN(ChatCryptoTests)
#include "ChatCryptoTests.moc"
