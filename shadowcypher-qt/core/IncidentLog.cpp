#include "IncidentLog.h"
#include <QDateTime>
#include <QFile>
#include <QJsonDocument>
#include <QSaveFile>

namespace shadow {
namespace {
QString iso(qint64 ms) { return QDateTime::fromMSecsSinceEpoch(ms).toUTC().toString(Qt::ISODate); }
}

IncidentLog::IncidentLog(QString path) : m_path(std::move(path)) {}

void IncidentLog::load() {
    QFile f(m_path);
    if (m_path.isEmpty() || !f.open(QIODevice::ReadOnly)) return;
    m_items = QJsonDocument::fromJson(f.readAll()).array();
    for (const QJsonValue& v : std::as_const(m_items))
        m_nextId = std::max(m_nextId, v.toObject().value(QStringLiteral("id")).toInt() + 1);
}

void IncidentLog::save() const {
    if (m_path.isEmpty()) return;
    QSaveFile f(m_path);
    if (!f.open(QIODevice::WriteOnly)) return;
    f.write(QJsonDocument(m_items).toJson(QJsonDocument::Compact));
    f.commit();
}

QJsonObject IncidentLog::add(const QString& type, const QString& severity, const QString& subject,
                             const QString& description, qint64 nowMs, bool* isNew) {
    for (int i = 0; i < m_items.size(); ++i) {
        QJsonObject o = m_items[i].toObject();
        if (o.value(QStringLiteral("type")).toString() != type ||
            o.value(QStringLiteral("subject")).toString() != subject ||
            o.value(QStringLiteral("status")).toString() != QStringLiteral("open"))
            continue;
        const qint64 last = QDateTime::fromString(o.value(QStringLiteral("last_seen")).toString(), Qt::ISODate)
                                .toMSecsSinceEpoch();
        if (nowMs - last > kMergeMs) break;
        o[QStringLiteral("count")]       = o.value(QStringLiteral("count")).toInt(1) + 1;
        o[QStringLiteral("last_seen")]   = iso(nowMs);
        o[QStringLiteral("description")] = description;
        m_items.removeAt(i);
        m_items.prepend(o);
        save();
        if (isNew) *isNew = false;
        return o;
    }
    QJsonObject o{{QStringLiteral("id"), m_nextId++},
                  {QStringLiteral("type"), type},
                  {QStringLiteral("severity"), severity},
                  {QStringLiteral("subject"), subject},
                  {QStringLiteral("description"), description},
                  {QStringLiteral("status"), QStringLiteral("open")},
                  {QStringLiteral("count"), 1},
                  {QStringLiteral("first_seen"), iso(nowMs)},
                  {QStringLiteral("last_seen"), iso(nowMs)}};
    m_items.prepend(o);
    // Over the limit: the oldest acknowledged go first, then the oldest of all.
    while (m_items.size() > kMax) {
        int drop = static_cast<int>(m_items.size()) - 1;
        for (int i = drop; i >= 0; --i)
            if (m_items[i].toObject().value(QStringLiteral("status")).toString() != QStringLiteral("open")) {
                drop = i;
                break;
            }
        m_items.removeAt(drop);
    }
    save();
    if (isNew) *isNew = true;
    return o;
}

bool IncidentLog::acknowledge(int id) {
    for (int i = 0; i < m_items.size(); ++i) {
        QJsonObject o = m_items[i].toObject();
        if (o.value(QStringLiteral("id")).toInt() != id) continue;
        if (o.value(QStringLiteral("status")).toString() == QStringLiteral("acknowledged")) return true;
        o[QStringLiteral("status")] = QStringLiteral("acknowledged");
        m_items[i] = o;
        save();
        return true;
    }
    return false;
}

int IncidentLog::acknowledgeAll() {
    int n = 0;
    for (int i = 0; i < m_items.size(); ++i) {
        QJsonObject o = m_items[i].toObject();
        if (o.value(QStringLiteral("status")).toString() != QStringLiteral("open")) continue;
        o[QStringLiteral("status")] = QStringLiteral("acknowledged");
        m_items[i] = o;
        ++n;
    }
    if (n) save();
    return n;
}

int IncidentLog::openCount() const {
    int n = 0;
    for (const QJsonValue& v : m_items)
        if (v.toObject().value(QStringLiteral("status")).toString() == QStringLiteral("open")) ++n;
    return n;
}

}  // namespace shadow
