// Tests for shadowos-guide: that what it teaches is true, that it opens by
// itself until somebody has closed it, and that every page can be read.
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QLabel>
#include <QPushButton>
#include <QScrollArea>
#include <QScrollBar>
#include <QStackedWidget>
#include <QTemporaryDir>
#include <QtTest>
#include "Guide.h"
#include "Keys.h"
#include "Machine.h"

class GuideTests : public QObject {
    Q_OBJECT

    QTemporaryDir m_home;
    static QPushButton* named(Guide& guide, const QString& text) {
        for (QPushButton* b : guide.findChildren<QPushButton*>())
            if (b->text() == text) return b;
        return nullptr;
    }

private slots:
    void initTestCase() {
        QVERIFY(m_home.isValid());
        qputenv("HOME", m_home.path().toUtf8());
        qputenv("XDG_CONFIG_HOME", (m_home.path() + "/.config").toUtf8());
    }

    // Each key it shows is one the desktop has, in the file that gives it them.
    void keysAreReal() {
        QFile file(DESKTOP_CONFIG);
        QVERIFY2(file.open(QIODevice::ReadOnly), DESKTOP_CONFIG);
        const QString config = QString::fromUtf8(file.readAll());
        QVector<Key> keys = openingKeys() + windowKeys();
        QVERIFY(keys.size() >= 8);
        for (const Key& key : keys) {
            const QRegularExpression bound("^(run|hl\\.bind)\\(mod \\.\\. \" \\+ " + QRegularExpression::escape(key.bound) + "\"",
                                           QRegularExpression::MultilineOption);
            QVERIFY2(bound.match(config).hasMatch(), qPrintable("the desktop has no Windows + " + key.press));
        }
        // And the two it names in its texts.
        QVERIFY(config.contains("run(mod .. \" + M\","));
        QVERIFY(config.contains("hl.bind(mod .. \" + mouse:272\", hl.dsp.window.drag()"));
    }

    // What a button starts is what the key starts.
    void buttonsDoWhatTheKeysDo() {
        QFile file(DESKTOP_CONFIG);
        QVERIFY(file.open(QIODevice::ReadOnly));
        const QString config = QString::fromUtf8(file.readAll());
        for (const Key& key : openingKeys()) {
            const QString program = key.run.first() == "sh" ? key.run.last() : key.run.join(' ');
            QVERIFY2(config.contains("\"" + program + "\"") || config.contains("/usr/local/bin/" + program + "\""),
                     qPrintable("nothing in the desktop starts: " + program));
        }
    }

    void network_data() {
        QTest::addColumn<QString>("said");
        QTest::addColumn<bool>("online");
        QTest::addColumn<QString>("shown");
        QTest::newRow("cable") << "ethernet:connected:Wired connection 1\nwifi:disconnected:\n" << true << "through a cable";
        QTest::newRow("wifi") << "wifi:connected:Cafe\\: upstairs\nethernet:unavailable:\n" << true << "“Cafe: upstairs”";
        QTest::newRow("wifi, not joined") << "wifi:disconnected:\nloopback:connected (externally):lo\n" << false << "Choose your Wi-Fi";
        QTest::newRow("joining") << "wifi:connecting (getting IP configuration):Home\n" << false << "Choose your Wi-Fi";
        QTest::newRow("nothing") << "loopback:connected (externally):lo\n" << false << "no Wi-Fi in this computer";
        QTest::newRow("silence") << "" << false << "Plug in a cable";
    }
    void network() {
        QFETCH(QString, said);
        QFETCH(bool, online);
        QFETCH(QString, shown);
        bool is = !online;
        const QString text = Machine::network(said, &is);
        QCOMPARE(is, online);
        QVERIFY2(text.contains(shown), qPrintable(text));
    }

    // A name somebody gave their network is shown, and is not markup.
    void namesAreNotMarkup() {
        Guide guide;
        for (const QLabel* lbl : guide.findChildren<QLabel*>())
            if (lbl->wordWrap()) QCOMPARE(lbl->textFormat(), Qt::PlainText);
    }

    void seenOnlyOnceClosed() {
        QVERIFY(!Machine::seen());
        {
            Guide guide;
            guide.show();
            QVERIFY(!guide.closedByUser());
            for (int i = 1; i < guide.pages(); ++i) QTest::mouseClick(named(guide, "Next"), Qt::LeftButton);
            QPushButton* done = named(guide, "Start using ShadowOS");
            QVERIFY(done);
            QVERIFY(!guide.closedByUser());
            QTest::mouseClick(done, Qt::LeftButton);
            QVERIFY(guide.closedByUser());
            QVERIFY(!guide.isVisible());
        }
        QVERIFY(Machine::setSeen());
        QVERIFY(Machine::seen());
        QVERIFY(Machine::stampFile().endsWith("/.config/shadowos/welcome.stamp"));
    }

    // Says so when something does not open, instead of nothing at all.
    void saysWhenNothingOpens() {
        qputenv("PATH", m_home.path().toUtf8());
        Guide guide;
        guide.show();
        guide.goTo(guide.onlinePage() + 1);
        QPushButton* attempt = nullptr;
        for (QPushButton* b : guide.findChildren<QPushButton*>())
            if (b->text() == "Try it" && b->isVisible()) { attempt = b; break; }
        QVERIFY(attempt);
        QTest::mouseClick(attempt, Qt::LeftButton);
        const auto said = [&guide] {
            for (const QLabel* lbl : guide.findChildren<QLabel*>())
                if (lbl->isVisible() && lbl->text().contains("did not open")) return true;
            return false;
        };
        QTRY_VERIFY(said());
    }

    void torPercent() {
        QCOMPARE(Machine::torPercent("45 Loading relay descriptors"), 45);
        QCOMPARE(Machine::torPercent("100 Done"), 100);
        QCOMPARE(Machine::torPercent("0 Starting"), 0);
        for (const char* other : {"", "Done", "101 Done", "-3 Starting", "4five Loading"})
            QCOMPARE(Machine::torPercent(other), -1);
    }

    // A live system that waits to be told: the three ways are there, each does
    // what it says, and the page follows what comes of it. The programs are
    // stand-ins that write down how they were called.
    void goesOnline_data() {
        QTest::addColumn<QString>("press");
        QTest::addColumn<QString>("called");
        QTest::addColumn<int>("ends");
        QTest::addColumn<QString>("shown");
        QTest::addColumn<bool>("choices");
        QTest::newRow("directly") << "Connect" << "shadow-connect --direct" << 0 << "everything goes through Tor" << false;
        QTest::newRow("hidden") << "Connect hidden" << "shadow-connect --hidden" << 0 << "everything goes through Tor" << false;
        QTest::newRow("blocked") << "Connect" << "shadow-connect --direct" << 1 << "hiding it may help" << true;
        QTest::newRow("wrong clock") << "Connect" << "shadow-connect --direct" << 3 << "the clock is wrong" << true;
        QTest::newRow("not allowed") << "Connect" << "shadow-connect --direct" << 126 << "Nothing was changed" << true;
        QTest::newRow("without") << "Use no Tor" << "shadow-mode normal" << 126 << "no password was accepted" << true;
    }
    void goesOnline() {
        QFETCH(QString, press);
        QFETCH(QString, called);
        QFETCH(int, ends);
        QFETCH(QString, shown);
        QFETCH(bool, choices);
        QTemporaryDir machine;
        const auto put = [&machine](const QString& path, const QByteArray& what, bool program = false) {
            const QString full = machine.path() + path;
            QDir().mkpath(QFileInfo(full).path());
            QFile file(full);
            QVERIFY(file.open(QIODevice::WriteOnly));
            file.write(what);
            file.close();
            if (program) QVERIFY(file.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner));
        };
        put("/etc/shadowos/live-iso", "");
        put("/etc/shadowos/live-password", "amber-otter\n");
        put("/var/lib/shadowos/current-mode", "privacy\n");
        put("/run/shadowos/tor-waits", "");
        const QByteArray root = machine.path().toUtf8();
        put("/bin/shadow-mode", "#!/bin/sh\n", true);
        put("/bin/shadow-connect", "#!/bin/sh\nif [ -e " + root + "/run/shadowos/tor-waits ]; then echo waiting; else echo connecting; fi\n", true);
        put("/bin/nmcli", "#!/bin/sh\necho 'ethernet:connected:Wired connection 1'\n", true);
        put("/bin/pkexec", "#!/bin/sh\necho \"${1##*/} $2\" > " + root + "/called\n"
            "echo '10 Connected to a relay'\necho 'something else'\n"
            + (ends == 0 || ends == 1 ? "rm " + root + "/run/shadowos/tor-waits\n" : QByteArray())
            + "echo 'the clock is wrong' >&2\nexit " + QByteArray::number(ends) + "\n", true);
        const QByteArray path_before = qgetenv("PATH");
        qputenv("PATH", root + "/bin:/usr/bin:/bin");
        Machine::setRoot(machine.path());
        QVERIFY(Machine::torWaits());
        {
            Guide guide;
            guide.goTo(guide.onlinePage());
            guide.show();
            const auto says = [&guide](const QString& text) {
                for (const QLabel* lbl : guide.findChildren<QLabel*>())
                    if (lbl->isVisible() && lbl->text().contains(text)) return true;
                return false;
            };
            QVERIFY(says("Nothing leaves this computer yet"));
            QTRY_VERIFY(says("through a cable"));
            QPushButton* go = named(guide, press);
            QVERIFY(go && go->isVisible() && go->isEnabled());
            QTest::mouseClick(go, Qt::LeftButton);
            QVERIFY(!go->isEnabled());
            QTRY_VERIFY2(says(shown), qPrintable(shown));
            QCOMPARE(go->isVisible(), choices);
            QFile file(machine.path() + "/called");
            QVERIFY(file.open(QIODevice::ReadOnly));
            QCOMPARE(QString::fromUtf8(file.readAll()).trimmed(), called);
            if (choices) QTRY_VERIFY(go->isEnabled());
            else QVERIFY(says("Windows + Shift + B") && says("downloaded the first time"));
        }
        Machine::setRoot("");
        qputenv("PATH", path_before);
    }

    // Enter does what the focused button does, all the way through.
    void enterGoesOn() {
        Guide guide;
        guide.show();
        QVERIFY(QTest::qWaitForWindowActive(&guide));
        for (int i = 1; i < guide.pages(); ++i) {
            QTest::keyClick(&guide, i % 2 ? Qt::Key_Return : Qt::Key_Enter);
            QCOMPARE(guide.current(), i);
        }
    }

    // Closed while a change is under way, it goes out of sight and sees the
    // change to its end before it ends itself.
    void seesAChangeThrough() {
        QTemporaryDir bin;
        QFile slow(bin.path() + "/pkexec");
        QVERIFY(slow.open(QIODevice::WriteOnly));
        slow.write("#!/bin/sh\nsleep 1\necho still there && : > " + bin.path().toUtf8() + "/finished\n");
        slow.close();
        slow.setPermissions(QFile::ReadOwner | QFile::WriteOwner | QFile::ExeOwner);
        const QByteArray path_before = qgetenv("PATH");
        qputenv("PATH", bin.path().toUtf8() + ":/usr/bin:/bin");
        Guide guide;
        guide.goTo(guide.onlinePage() + 3);
        guide.show();
        QPushButton* change = nullptr;
        for (QPushButton* b : guide.findChildren<QPushButton*>())
            if (b->text() == "Switch" && b->isVisible()) { change = b; break; }
        QVERIFY(change);
        QTest::mouseClick(change, Qt::LeftButton);
        guide.close();
        QVERIFY(!guide.isVisible());
        QVERIFY(!QFile::exists(bin.path() + "/finished"));
        QCOMPARE(qApp->exec(), 0);
        QVERIFY(QFile::exists(bin.path() + "/finished"));
        QGuiApplication::setQuitOnLastWindowClosed(true);
        qputenv("PATH", path_before);
    }

    // No page is wider than the smallest window, and the usual one shows each
    // page whole. Writes pictures of them where GUIDE_PICTURES says.
    void pagesFit_data() {
        QTest::addColumn<bool>("waits");
        QTest::newRow("as installed") << false;
        QTest::newRow("a live system that waits") << true;
    }
    void pagesFit() {
        QFETCH(bool, waits);
        QTemporaryDir machine;
        if (waits) {
            for (const char* path : {"/etc/shadowos", "/var/lib/shadowos", "/run/shadowos"}) QDir().mkpath(machine.path() + path);
            for (const auto& [path, text] : {std::pair{"/etc/shadowos/live-iso", ""}, {"/etc/shadowos/live-password", "amber-otter"},
                                             {"/var/lib/shadowos/current-mode", "privacy"}, {"/run/shadowos/tor-waits", ""}}) {
                QFile file(machine.path() + path);
                QVERIFY(file.open(QIODevice::WriteOnly));
                file.write(text);
            }
            Machine::setRoot(machine.path());
        }
        const auto back = qScopeGuard([] { Machine::setRoot(""); });
        Guide guide;
        guide.resize(860, 640);
        guide.show();
        QVERIFY(QTest::qWaitForWindowExposed(&guide));
        const QString pictures = qEnvironmentVariable("GUIDE_PICTURES");
        for (int i = 0; i < guide.pages(); ++i) {
            guide.goTo(i);
            QCoreApplication::processEvents();
            auto* area = qobject_cast<QScrollArea*>(guide.findChild<QStackedWidget*>()->currentWidget());
            QVERIFY(area);
            if (!pictures.isEmpty()) QVERIFY(guide.grab().save(QString("%1/page%2%3.png").arg(pictures).arg(i + 1).arg(waits ? "-waits" : "")));
            QVERIFY2(area->verticalScrollBar()->maximum() == 0,
                     qPrintable(QString("page %1 is %2 too tall").arg(i + 1).arg(area->verticalScrollBar()->maximum())));
            QVERIFY(area->widget()->minimumSizeHint().width() <= 600);
        }
    }
};

QTEST_MAIN(GuideTests)
#include "tests.moc"
