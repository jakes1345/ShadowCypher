#pragma once
#include "Blocklist.h"
#include <QDateTime>
#include <QJsonArray>
#include <QList>
#include <QObject>
#include <QUrl>
#include <memory>

class QNetworkAccessManager;

namespace shadow {

// Keeps the block lists on disk and up to date, and builds the Blocklist the
// DNS filter uses from them. Each list is downloaded from its publisher,
// saved, and read again from disk at the next start, so blocking works from
// the moment the box boots, before it is online. Updates ask the publisher
// whether the list changed (ETag and Last-Modified) and download it only if
// it did. A list that fails to download keeps its last good copy.
class BlocklistStore : public QObject {
    Q_OBJECT
public:
    struct Source {
        QString name;
        QUrl    url;
    };
    struct State {
        int       entries = 0;
        QDateTime fetchedAt;    // last successful download or "not changed" answer
        QString   error;        // why the last update failed, if it did
    };

    static constexpr qint64 kMaxListBytes = 64LL * 1024 * 1024;

    BlocklistStore(QString directory, QList<Source> sources, QStringList allowed, QObject* parent = nullptr);
    ~BlocklistStore() override;

    // Builds the list from what is on disk. Call once at start.
    void load();
    // Downloads every list that changed and rebuilds; emits changed() if anything did.
    void update(int timeoutMs = 120000);
    bool updating() const { return m_running > 0; }

    void setAllowed(const QStringList& names);
    QStringList allowed() const { return m_allowed; }
    const Blocklist* current() const { return m_current.get(); }
    QJsonArray status() const;

signals:
    void changed();
    void updateFinished();

private:
    QString filePath(const Source& s, const char* suffix) const;
    void    rebuild();
    void    fetch(const Source& s, int timeoutMs);
    void    doneOne(bool rebuildNeeded);

    QString                    m_dir;
    QList<Source>              m_sources;
    QStringList                m_allowed;
    std::unique_ptr<Blocklist> m_current;
    QHash<QString, State>      m_state;   // by URL
    QNetworkAccessManager*     m_net;
    int                        m_running = 0;
    bool                       m_dirty = false;
};

}  // namespace shadow
