#include "RegionPage.h"
#include "../theme.h"
#include "../ui.h"
#include <QCompleter>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHBoxLayout>
#include <QLabel>
#include <QLocale>
#include <QMap>
#include <QMessageBox>
#include <QProcess>
#include <QRegularExpression>
#include <QTextStream>
#include <QTimeZone>
#include <QVBoxLayout>
#include <algorithm>

namespace {

struct KeyboardList {
    QVector<QPair<QString, QString>> layouts;                 // code, name
    QMap<QString, QVector<QPair<QString, QString>>> variants; // layout → (code, name)
};

// The list X and Wayland compositors use themselves.
KeyboardList readKeyboards() {
    KeyboardList list;
    QFile f("/usr/share/X11/xkb/rules/base.lst");
    if (!f.open(QIODevice::ReadOnly | QIODevice::Text)) {
        list.layouts.append(qMakePair(QString("us"), QString("English (US)")));
        return list;
    }
    static const QRegularExpression layoutLine(R"(^\s+(\S+)\s+(.+)$)");
    static const QRegularExpression variantLine(R"(^\s+(\S+)\s+(\S+):\s+(.+)$)");
    QString section;
    QTextStream in(&f);
    while (!in.atEnd()) {
        const QString line = in.readLine();
        if (line.startsWith('!')) { section = line.mid(1).trimmed(); continue; }
        if (section == "layout") {
            const auto m = layoutLine.match(line);
            if (m.hasMatch()) list.layouts.append(qMakePair(m.captured(1), m.captured(2).trimmed()));
        } else if (section == "variant") {
            const auto m = variantLine.match(line);
            if (m.hasMatch()) list.variants[m.captured(2)].append(qMakePair(m.captured(1), m.captured(3).trimmed()));
        }
    }
    std::sort(list.layouts.begin(), list.layouts.end(),
              [](const auto& a, const auto& b) { return a.second.localeAwareCompare(b.second) < 0; });
    return list;
}

// The UTF-8 locales glibc can generate, from the list locale-gen reads.
QStringList readLocales() {
    QStringList locales;
    QFile f("/etc/locale.gen");
    if (f.open(QIODevice::ReadOnly | QIODevice::Text)) {
        static const QRegularExpression line(R"(^#?([a-z]{2,3}_[A-Z]{2}\.UTF-8(@[a-z]+)?) UTF-8\s*$)");
        QTextStream in(&f);
        while (!in.atEnd()) {
            const auto m = line.match(in.readLine());
            if (m.hasMatch()) locales.append(m.captured(1));
        }
    }
    if (!locales.contains("en_US.UTF-8")) locales.prepend("en_US.UTF-8");
    locales.removeDuplicates();
    return locales;
}

QString localeLabel(const QString& code) {
    const QLocale l(code.section('.', 0, 0));
    const QString language = QLocale::languageToString(l.language());
    const QString territory = QLocale::territoryToString(l.territory());
    QString label = QString("%1 (%2)").arg(language, territory);
    if (code.contains('@')) label += " — " + code.section('@', 1);
    return label;
}

const KeyboardList& keyboards() {
    static const KeyboardList list = readKeyboards();
    return list;
}

} // namespace

RegionPage::RegionPage(InstallState* state, QWidget* parent)
    : QWidget(parent), m_state(state)
{
    auto* lay = new QVBoxLayout(this);
    lay->setContentsMargins(48, 40, 48, 40);
    lay->setSpacing(16);

    Ui::addHeader(lay, "STEP 1 — KEYBOARD AND REGION", "Keyboard, language and time zone",
        "The keyboard layout takes effect right away, so the passwords you type on the next pages "
        "come out the same when you type them on the installed system.");

    // ── Keyboard ──
    m_layout = new QComboBox;
    m_layout->setStyleSheet(Ui::entryStyle());
    m_layout->setMaxVisibleItems(14);
    for (const auto& l : keyboards().layouts) m_layout->addItem(l.second, l.first);
    m_layout->setCurrentIndex(std::max(0, m_layout->findData(m_state->kbLayout)));

    m_variant = new QComboBox;
    m_variant->setStyleSheet(Ui::entryStyle());
    m_variant->setMaxVisibleItems(14);
    fillVariants();

    auto* kbRow = new QHBoxLayout;
    kbRow->setSpacing(12);
    kbRow->addWidget(Ui::field("Keyboard layout", m_layout), 1);
    kbRow->addWidget(Ui::field("Variant", m_variant), 1);
    lay->addLayout(kbRow);

    m_tryOut = new QLineEdit;
    m_tryOut->setPlaceholderText("Type here to try the layout: letters, digits and the symbols you use in passwords");
    m_tryOut->setStyleSheet(Ui::entryStyle());
    lay->addWidget(m_tryOut);

    connect(m_layout, &QComboBox::currentIndexChanged, this, [this] {
        fillVariants();
        applyKeyboard();
    });
    connect(m_variant, &QComboBox::currentIndexChanged, this, [this] { applyKeyboard(); });

    // ── Language ──
    m_locale = new QComboBox;
    m_locale->setStyleSheet(Ui::entryStyle());
    m_locale->setMaxVisibleItems(14);
    QVector<QPair<QString, QString>> locales;
    for (const QString& code : readLocales()) locales.append(qMakePair(localeLabel(code), code));
    std::sort(locales.begin(), locales.end(),
              [](const auto& a, const auto& b) { return a.first.localeAwareCompare(b.first) < 0; });
    for (const auto& l : locales) m_locale->addItem(l.first, l.second);
    m_locale->setCurrentIndex(std::max(0, m_locale->findData(m_state->locale)));

    // ── Time zone ──
    m_timezone = new QComboBox;
    m_timezone->setStyleSheet(Ui::entryStyle());
    m_timezone->setMaxVisibleItems(14);
    m_timezone->setEditable(true);
    m_timezone->setInsertPolicy(QComboBox::NoInsert);
    QStringList zones{"UTC"};
    for (const QByteArray& id : QTimeZone::availableTimeZoneIds()) {
        const QString zone = QString::fromLatin1(id);
        if (zone.contains('/') && !zone.startsWith("Etc/") && !zone.startsWith("posix/")
            && !zone.startsWith("right/") && QFile::exists("/usr/share/zoneinfo/" + zone)) {
            zones.append(zone);
        }
    }
    zones.removeDuplicates();
    m_timezone->addItems(zones);
    m_timezone->completer()->setCompletionMode(QCompleter::PopupCompletion);
    m_timezone->completer()->setFilterMode(Qt::MatchContains);
    m_timezone->completer()->setCaseSensitivity(Qt::CaseInsensitive);
    m_timezone->setCurrentText(m_state->timezone);

    auto* regionRow = new QHBoxLayout;
    regionRow->setSpacing(12);
    regionRow->addWidget(Ui::field("Language and formats", m_locale), 1);
    regionRow->addWidget(Ui::field("Time zone (type to search)", m_timezone), 1);
    lay->addLayout(regionRow);

    lay->addWidget(Ui::hint(
        "UTC is the default on purpose: the system then carries no trace of where it is used, "
        "and the clock shows UTC. Choose your own zone if you would rather have local time."));
    lay->addStretch();
}

void RegionPage::fillVariants() {
    const QString layout = m_layout->currentData().toString();
    m_variant->blockSignals(true);
    m_variant->clear();
    m_variant->addItem("Default", QString());
    for (const auto& v : keyboards().variants.value(layout)) m_variant->addItem(v.second, v.first);
    int index = 0;
    if (layout == m_state->kbLayout && !m_state->kbVariant.isEmpty()) {
        index = std::max(0, m_variant->findData(m_state->kbVariant));
    }
    m_variant->setCurrentIndex(index);
    m_variant->setEnabled(m_variant->count() > 1);
    m_variant->blockSignals(false);
}

// Switch the running session to the chosen layout. The installer runs as root
// on the live user's Hyprland session; shadowos-install hands over the
// session's address in the environment.
void RegionPage::applyKeyboard() {
    static const QRegularExpression safe("^[A-Za-z0-9_-]*$");
    const QString layout  = m_layout->currentData().toString();
    const QString variant = m_variant->currentData().toString();
    if (layout.isEmpty() || !safe.match(layout).hasMatch() || !safe.match(variant).hasMatch()) return;
    if (qEnvironmentVariableIsEmpty("HYPRLAND_INSTANCE_SIGNATURE")) return;
    const QString lua = QString(R"(hl.config({ input = { kb_layout = "%1", kb_variant = "%2" } }))")
                            .arg(layout, variant);
    QProcess::startDetached("hyprctl", {"eval", lua});
    m_tryOut->clear();
}

bool RegionPage::validate() {
    const QString zone = m_timezone->currentText().trimmed();
    static const QRegularExpression zoneName("^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$");
    if (!zoneName.match(zone).hasMatch() || !QFile::exists("/usr/share/zoneinfo/" + zone)
        || QFileInfo("/usr/share/zoneinfo/" + zone).isDir()) {
        QMessageBox::warning(this, "Time zone", "Choose a time zone from the list, or UTC.");
        return false;
    }
    return true;
}

void RegionPage::save() {
    m_state->kbLayout  = m_layout->currentData().toString();
    m_state->kbVariant = m_variant->currentData().toString();
    m_state->kbLabel   = m_variant->currentIndex() > 0 ? m_variant->currentText() : m_layout->currentText();
    m_state->locale    = m_locale->currentData().toString();
    m_state->timezone  = m_timezone->currentText().trimmed();
}
