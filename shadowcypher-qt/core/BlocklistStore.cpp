#include "BlocklistStore.h"
#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QSaveFile>

namespace shadow {

BlocklistStore::BlocklistStore(QString directory, QList<Source> sources, QStringList allowed, QObject* parent)
    : QObject(parent), m_dir(std::move(directory)), m_sources(std::move(sources)), m_allowed(std::move(allowed)),
      m_current(std::make_unique<Blocklist>()), m_net(new QNetworkAccessManager(this)) {
    QDir().mkpath(m_dir);
}

BlocklistStore::~BlocklistStore() = default;

QString BlocklistStore::filePath(const Source& s, const char* suffix) const {
    const QByteArray hash = QCryptographicHash::hash(s.url.toEncoded(), QCryptographicHash::Sha256).toHex().left(24);
    return m_dir + QLatin1Char('/') + QString::fromLatin1(hash) + QLatin1String(suffix);
}

void BlocklistStore::load() {
    for (const Source& s : std::as_const(m_sources)) {
        QFile meta(filePath(s, ".json"));
        if (!meta.open(QIODevice::ReadOnly)) continue;
        const QJsonObject m = QJsonDocument::fromJson(meta.readAll()).object();
        m_state[s.url.toString()].fetchedAt =
            QDateTime::fromString(m.value(QStringLiteral("fetched_at")).toString(), Qt::ISODate);
    }
    rebuild();
}

void BlocklistStore::setAllowed(const QStringList& names) {
    m_allowed = names;
    rebuild();
}

void BlocklistStore::rebuild() {
    auto next = std::make_unique<Blocklist>();
    for (const Source& s : std::as_const(m_sources)) {
        QFile f(filePath(s, ".txt"));
        State& st = m_state[s.url.toString()];
        if (!f.open(QIODevice::ReadOnly)) {
            st.entries = 0;
            continue;
        }
        const Blocklist::ParseResult parsed = Blocklist::parse(f.readAll());
        st.entries = static_cast<int>(parsed.domains.size());
        next->addBlocked(parsed.domains, s.name);
    }
    for (const QString& a : std::as_const(m_allowed)) next->addAllowed(a.toLatin1());
    // Whoever holds the old list is told before it goes.
    std::unique_ptr<Blocklist> old = std::move(m_current);
    m_current = std::move(next);
    emit changed();
}

void BlocklistStore::update(int timeoutMs) {
    if (m_running > 0) return;
    if (m_sources.isEmpty()) {
        emit updateFinished();
        return;
    }
    m_dirty = false;
    m_running = static_cast<int>(m_sources.size());
    for (const Source& s : std::as_const(m_sources)) fetch(s, timeoutMs);
}

void BlocklistStore::fetch(const Source& s, int timeoutMs) {
    QNetworkRequest req(s.url);
    req.setTransferTimeout(timeoutMs);
    req.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::NoLessSafeRedirectPolicy);
    req.setMaximumRedirectsAllowed(5);
    QFile meta(filePath(s, ".json"));
    const bool haveCopy = QFile::exists(filePath(s, ".txt"));
    if (haveCopy && meta.open(QIODevice::ReadOnly)) {
        const QJsonObject m = QJsonDocument::fromJson(meta.readAll()).object();
        const QString etag = m.value(QStringLiteral("etag")).toString();
        const QString modified = m.value(QStringLiteral("last_modified")).toString();
        if (!etag.isEmpty()) req.setRawHeader("If-None-Match", etag.toLatin1());
        if (!modified.isEmpty()) req.setRawHeader("If-Modified-Since", modified.toLatin1());
    }
    QNetworkReply* reply = m_net->get(req);
    connect(reply, &QNetworkReply::downloadProgress, reply, [reply](qint64 received, qint64) {
        if (received > kMaxListBytes) reply->abort();
    });
    connect(reply, &QNetworkReply::finished, this, [this, reply, s]() {
        reply->deleteLater();
        State& st = m_state[s.url.toString()];
        const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        if (status == 304) {
            st.fetchedAt = QDateTime::currentDateTimeUtc();
            st.error.clear();
            doneOne(false);
            return;
        }
        const QByteArray body = reply->readAll();
        QString why;
        if (reply->error() != QNetworkReply::NoError) why = reply->errorString();
        else if (status != 200) why = QStringLiteral("HTTP ") + QString::number(status);
        else if (body.size() > kMaxListBytes) why = QStringLiteral("list larger than 64 MB");
        else if (Blocklist::parse(body).domains.isEmpty()) why = QStringLiteral("no names in the download");
        if (!why.isEmpty()) {
            st.error = why;
            qWarning("[lists] %s: %s", qPrintable(s.name), qPrintable(why));
            doneOne(false);
            return;
        }
        QSaveFile out(filePath(s, ".txt"));
        if (!out.open(QIODevice::WriteOnly) || out.write(body) != body.size() || !out.commit()) {
            st.error = QStringLiteral("could not save: ") + out.errorString();
            doneOne(false);
            return;
        }
        st.fetchedAt = QDateTime::currentDateTimeUtc();
        st.error.clear();
        QSaveFile meta(filePath(s, ".json"));
        if (meta.open(QIODevice::WriteOnly)) {
            meta.write(QJsonDocument(QJsonObject{
                {QStringLiteral("url"), s.url.toString()},
                {QStringLiteral("etag"), QString::fromLatin1(reply->rawHeader("ETag"))},
                {QStringLiteral("last_modified"), QString::fromLatin1(reply->rawHeader("Last-Modified"))},
                {QStringLiteral("fetched_at"), st.fetchedAt.toString(Qt::ISODate)}}).toJson());
            meta.commit();
        }
        doneOne(true);
    });
}

void BlocklistStore::doneOne(bool rebuildNeeded) {
    m_dirty = m_dirty || rebuildNeeded;
    if (--m_running > 0) return;
    if (m_dirty) rebuild();
    emit updateFinished();
}

QJsonArray BlocklistStore::status() const {
    QJsonArray out;
    for (const Source& s : m_sources) {
        const State st = m_state.value(s.url.toString());
        QJsonObject o{{QStringLiteral("name"), s.name},
                      {QStringLiteral("url"), s.url.toString()},
                      {QStringLiteral("entries"), st.entries}};
        if (st.fetchedAt.isValid()) o[QStringLiteral("updated")] = st.fetchedAt.toUTC().toString(Qt::ISODate);
        if (!st.error.isEmpty()) o[QStringLiteral("error")] = st.error;
        out.append(o);
    }
    return out;
}

}  // namespace shadow
