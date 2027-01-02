// Tests for shadowos-guide: that what it teaches is true, that it opens by
// itself until somebody has closed it, and that every page can be read.
#include <QFile>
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
        guide.goTo(1);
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

    // No page is wider than the smallest window, and the usual one shows each
    // page whole. Writes pictures of them where GUIDE_PICTURES says.
    void pagesFit() {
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
            if (!pictures.isEmpty()) QVERIFY(guide.grab().save(QString("%1/page%2.png").arg(pictures).arg(i + 1)));
            QVERIFY2(area->verticalScrollBar()->maximum() == 0,
                     qPrintable(QString("page %1 is %2 too tall").arg(i + 1).arg(area->verticalScrollBar()->maximum())));
            QVERIFY(area->widget()->minimumSizeHint().width() <= 600);
        }
    }
};

QTEST_MAIN(GuideTests)
#include "tests.moc"
