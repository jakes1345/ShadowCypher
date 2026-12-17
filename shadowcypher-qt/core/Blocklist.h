#pragma once
#include <QByteArray>
#include <QHash>
#include <QSet>
#include <QString>
#include <QStringList>

namespace shadow {

// The names the DNS blocker refuses to look up: ad servers, trackers and known
// malware hosts, read from published lists. Blocking a name blocks every name
// under it, so blocking doubleclick.net also blocks ad.doubleclick.net. A name
// on the allow list is never blocked, nor is anything under it, whatever the
// block lists say: that is how a page or app a list broke gets fixed.
//
// What this cannot block: ads served from the same name as what they sit in
// (YouTube's, most in-app video ads), or anything a device looks up some other
// way than through this box: an app with its own DNS-over-HTTPS, a VPN, or a
// phone set to a private DNS server.
class Blocklist {
public:
    struct ParseResult {
        QList<QByteArray> domains;
        int               skipped = 0;  // lines that were not comments but held no usable name
    };

    // Reads any of the formats lists are published in, one entry per line:
    //   hosts files:     "0.0.0.0 ads.example.com" (several names after the address are fine)
    //   plain lists:     "ads.example.com"
    //   Adblock rules:   "||ads.example.com^", only when the rule is a whole name and nothing else
    // Comments start with # or !. Entries naming this machine (localhost and the
    // like) and anything that is not a valid name are left out.
    static ParseResult parse(const QByteArray& text);

    // A name in the form the blocker compares: lower case, no final dot,
    // only letters, digits, hyphens, underscores and dots between labels.
    // Empty when the text is not a valid name.
    static QByteArray normalise(QByteArray name);

    void addBlocked(const QList<QByteArray>& domains, const QString& source);
    void addAllowed(const QByteArray& domain);
    void clear();

    // Whether looking up name should be refused, and if so which list said so.
    bool    blocked(const QByteArray& name, QString* source = nullptr) const;
    bool    allowed(const QByteArray& name) const;
    int     size() const { return static_cast<int>(m_blocked.size()); }
    QStringList allowList() const;

private:
    // Each blocked name, and the index of the first list in m_sources that had it.
    QHash<QByteArray, int> m_blocked;
    QSet<QByteArray>       m_allowed;
    QStringList            m_sources;
};

}  // namespace shadow
