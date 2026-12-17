#include "CveStore.h"
#include <QDateTime>
#include <QFile>
#include <QJsonDocument>
#include <QMutexLocker>
#include <QSaveFile>
#include <algorithm>
#include <functional>

namespace shadow {

CveStore::CveStore(QString path, int maxRows) : m_path(std::move(path)), m_maxRows(maxRows) {}

void CveStore::load() {
    QMutexLocker lock(&m_mutex);
    m_rows.clear();
    m_lastUpdatedMs = 0;
    QFile f(m_path);
    if (!f.open(QIODevice::ReadOnly)) return;
    const QJsonDocument doc = QJsonDocument::fromJson(f.readAll());
    if (!doc.isObject()) return;
    const QJsonObject root = doc.object();
    m_lastUpdatedMs = static_cast<qint64>(root.value(QStringLiteral("updated_ms")).toDouble());
    for (const QJsonValue& v : root.value(QStringLiteral("rows")).toArray()) {
        const QJsonObject row = v.toObject();
        const QString id = row.value(QStringLiteral("cve_id")).toString();
        if (!id.isEmpty()) m_rows.insert(id, row);
    }
}

bool CveStore::upsert(const QJsonArray& rows, qint64 nowMs) {
    QMutexLocker lock(&m_mutex);
    bool changed = false;
    for (const QJsonValue& v : rows) {
        QJsonObject row = v.toObject();
        const QString id = row.value(QStringLiteral("cve_id")).toString();
        if (id.isEmpty()) continue;
        QJsonArray refs = row.value(QStringLiteral("references")).toArray();
        while (refs.size() > kMaxRefs) refs.removeLast();
        row[QStringLiteral("references")] = refs;
        row[QStringLiteral("cached_ms")] = static_cast<double>(nowMs);
        m_rows.insert(id, row);
        changed = true;
    }
    if (!changed) return true;

    if (m_rows.size() > m_maxRows) {
        QList<QPair<QString, QString>> byAge;  // (published, id)
        for (auto it = m_rows.cbegin(); it != m_rows.cend(); ++it)
            byAge.append({it.value().value(QStringLiteral("published")).toString(), it.key()});
        std::sort(byAge.begin(), byAge.end());
        const int drop = static_cast<int>(m_rows.size()) - m_maxRows;
        for (int i = 0; i < drop; ++i) m_rows.remove(byAge[i].second);
    }
    m_lastUpdatedMs = nowMs;
    return save();
}

bool CveStore::save() const {
    QJsonArray rows;
    for (const QJsonObject& r : m_rows) rows.append(r);
    QJsonObject root;
    root[QStringLiteral("updated_ms")] = static_cast<double>(m_lastUpdatedMs);
    root[QStringLiteral("rows")] = rows;
    QSaveFile f(m_path);
    if (!f.open(QIODevice::WriteOnly)) return false;
    f.write(QJsonDocument(root).toJson(QJsonDocument::Compact));
    return f.commit();
}

QJsonArray CveStore::newestFirst(const std::function<bool(const QJsonObject&)>& keep, int limit) const {
    QList<QJsonObject> hits;
    for (const QJsonObject& r : m_rows)
        if (keep(r)) hits.append(r);
    std::sort(hits.begin(), hits.end(), [](const QJsonObject& a, const QJsonObject& b) {
        const QString pa = a.value(QStringLiteral("published")).toString();
        const QString pb = b.value(QStringLiteral("published")).toString();
        return pa != pb ? pa > pb : a.value(QStringLiteral("cve_id")).toString() > b.value(QStringLiteral("cve_id")).toString();
    });
    QJsonArray out;
    for (const QJsonObject& r : hits) {
        if (out.size() >= limit) break;
        out.append(r);
    }
    return out;
}

QJsonArray CveStore::recent(int days, qint64 nowMs, int limit) const {
    QMutexLocker lock(&m_mutex);
    // NVD publishes UTC timestamps without a zone, so they compare as strings.
    const QString cutoff = QDateTime::fromMSecsSinceEpoch(nowMs, Qt::UTC)
                               .addDays(-days).toString(QStringLiteral("yyyy-MM-ddTHH:mm:ss.zzz"));
    return newestFirst([&](const QJsonObject& r) {
        return r.value(QStringLiteral("published")).toString() >= cutoff;
    }, limit);
}

QJsonArray CveStore::search(const QString& keyword, int limit) const {
    const QStringList words = keyword.toLower().split(' ', Qt::SkipEmptyParts);
    if (words.isEmpty()) return {};
    QMutexLocker lock(&m_mutex);
    return newestFirst([&](const QJsonObject& r) {
        const QString hay = (r.value(QStringLiteral("cve_id")).toString() + ' '
                             + r.value(QStringLiteral("description")).toString()).toLower();
        for (const QString& w : words)
            if (!hay.contains(w)) return false;
        return true;
    }, limit);
}

int CveStore::size() const {
    QMutexLocker lock(&m_mutex);
    return static_cast<int>(m_rows.size());
}

qint64 CveStore::lastUpdatedMs() const {
    QMutexLocker lock(&m_mutex);
    return m_lastUpdatedMs;
}

}  // namespace shadow
