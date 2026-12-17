#pragma once
#include <QJsonArray>
#include <QJsonObject>
#include <QString>

namespace shadow {

// What the box has found, kept on disk so it survives a restart. The same
// finding about the same thing while one is still open is counted on that
// incident rather than added again, so an attack that goes on for an hour is
// one incident seen many times, not a page of them.
class IncidentLog {
public:
    static constexpr int    kMax      = 1000;
    static constexpr qint64 kMergeMs  = 6LL * 60 * 60 * 1000;

    explicit IncidentLog(QString path = {});
    void load();

    // Returns the incident as stored, and whether it is new.
    QJsonObject add(const QString& type, const QString& severity, const QString& subject,
                    const QString& description, qint64 nowMs, bool* isNew = nullptr);
    bool acknowledge(int id);
    int  acknowledgeAll();

    QJsonArray all() const { return m_items; }   // newest first
    int openCount() const;

private:
    void save() const;

    QString    m_path;
    QJsonArray m_items;
    int        m_nextId = 1;
};

}  // namespace shadow
