#pragma once
#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QMutex>
#include <QString>
#include <functional>

namespace shadow {

// On-disk cache of CVE rows, so the feed still works with no internet.
// Rows are the daemon's CVE rows (cve_id, published, description, ...).
// Thread-safe. A missing or unreadable file starts the store empty.
class CveStore {
public:
    static constexpr int kMaxRefs = 5;  // references kept per row, to bound the file size

    explicit CveStore(QString path, int maxRows = 10000);

    void load();
    // Adds or replaces rows by cve_id, stamps cached_ms, evicts the oldest
    // published rows past maxRows, then saves. Returns false if saving failed.
    bool upsert(const QJsonArray& rows, qint64 nowMs);

    // Newest first. "recent" keeps rows published within the last `days` days.
    QJsonArray recent(int days, qint64 nowMs, int limit = 50) const;
    // Case-insensitive match of every word of `keyword` against id + description.
    QJsonArray search(const QString& keyword, int limit = 50) const;

    int    size() const;
    qint64 lastUpdatedMs() const;

private:
    QJsonArray newestFirst(const std::function<bool(const QJsonObject&)>& keep, int limit) const;
    bool save() const;

    QString m_path;
    int     m_maxRows;
    mutable QMutex m_mutex;
    QHash<QString, QJsonObject> m_rows;
    qint64 m_lastUpdatedMs = 0;
};

}  // namespace shadow
