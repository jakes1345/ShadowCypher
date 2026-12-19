#include "Blocklist.h"
#include <QHostAddress>

namespace shadow {
namespace {

// Names hosts files list for this machine itself; blocking them would break it.
const QSet<QByteArray>& ownNames() {
    static const QSet<QByteArray> names = {
        "localhost", "localhost.localdomain", "local", "broadcasthost",
        "ip6-localhost", "ip6-loopback", "ip6-localnet", "ip6-mcastprefix",
        "ip6-allnodes", "ip6-allrouters", "ip6-allhosts", "0.0.0.0",
    };
    return names;
}

bool isAddress(const QByteArray& token) {
    return QHostAddress().setAddress(QString::fromLatin1(token));
}

// Calls fn with name and each name it sits under: a.b.c, b.c, c. Stops early when fn returns true.
template <typename Fn>
bool anySuffix(const QByteArray& name, Fn fn) {
    int at = 0;
    while (at < name.size()) {
        if (fn(at == 0 ? name : name.mid(at))) return true;
        const int dot = name.indexOf('.', at);
        if (dot < 0) break;
        at = dot + 1;
    }
    return false;
}

}  // namespace

QByteArray Blocklist::normalise(QByteArray name) {
    name = name.trimmed().toLower();
    if (name.endsWith('.')) name.chop(1);
    if (name.isEmpty() || name.size() > 253) return {};
    int label = 0;
    for (const char c : name) {
        if (c == '.') {
            if (label == 0) return {};
            label = 0;
            continue;
        }
        const bool ok = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_';
        if (!ok || ++label > 63) return {};
    }
    return label == 0 ? QByteArray() : name;
}

Blocklist::ParseResult Blocklist::parse(const QByteArray& text) {
    ParseResult result;
    auto take = [&result](const QByteArray& raw) {
        const QByteArray name = normalise(raw);
        // One label alone ("com") would block a whole top-level domain, and a
        // name made only of numbers is an address, not a name.
        bool numeric = true;
        for (const char c : name)
            if (c != '.' && (c < '0' || c > '9')) { numeric = false; break; }
        if (name.isEmpty() || !name.contains('.') || numeric || ownNames().contains(name)) {
            ++result.skipped;
            return;
        }
        result.domains.append(name);
    };

    for (QByteArray line : text.split('\n')) {
        line = line.trimmed();
        // Page-element rules ("site.com##.ad") hold a name but are not about
        // names: check before the # is read as the start of a comment.
        if (!line.startsWith('#') && (line.contains("##") || line.contains("#@#") ||
                                       line.contains("#?#") || line.contains("#$#"))) {
            ++result.skipped;
            continue;
        }
        const int hash = line.indexOf('#');
        if (hash >= 0) line.truncate(hash);
        line = line.trimmed();
        if (line.isEmpty() || line.startsWith('!') || line.startsWith('[')) continue;

        if (line.startsWith("||")) {
            // Only a rule that blocks a whole name: "||name^". Anything with a
            // path, a wildcard or options blocks less than the whole name, and
            // blocking the name instead would break more than the list meant.
            if (!line.endsWith('^')) { ++result.skipped; continue; }
            const QByteArray inner = line.mid(2, line.size() - 3);
            if (inner.contains('/') || inner.contains('*') || inner.contains('$') ||
                inner.contains('^') || inner.contains('|')) {
                ++result.skipped;
                continue;
            }
            take(inner);
            continue;
        }
        if (line.startsWith("@@")) {
            ++result.skipped;   // an exception rule: the allow list is set by the owner, not by lists
            continue;
        }

        const QList<QByteArray> tokens = line.simplified().split(' ');
        if (tokens.size() >= 2 && isAddress(tokens.first())) {
            for (int i = 1; i < tokens.size(); ++i) take(tokens[i]);
        } else if (tokens.size() == 1) {
            take(tokens.first());
        } else {
            ++result.skipped;
        }
    }
    return result;
}

void Blocklist::addBlocked(const QList<QByteArray>& domains, const QString& source) {
    int index = static_cast<int>(m_sources.indexOf(source));
    if (index < 0) {
        index = static_cast<int>(m_sources.size());
        m_sources.append(source);
    }
    m_blocked.reserve(m_blocked.size() + domains.size());
    for (const QByteArray& d : domains)
        if (!m_blocked.contains(d)) m_blocked.insert(d, index);
}

void Blocklist::addAllowed(const QByteArray& domain) {
    const QByteArray name = normalise(domain);
    if (!name.isEmpty()) m_allowed.insert(name);
}

void Blocklist::clear() {
    m_blocked.clear();
    m_allowed.clear();
    m_sources.clear();
}

bool Blocklist::allowed(const QByteArray& name) const {
    if (m_allowed.isEmpty()) return false;
    return anySuffix(name, [this](const QByteArray& s) { return m_allowed.contains(s); });
}

bool Blocklist::blocked(const QByteArray& name, QString* source) const {
    if (name.isEmpty() || allowed(name)) return false;
    return anySuffix(name, [this, source](const QByteArray& s) {
        const auto it = m_blocked.constFind(s);
        if (it == m_blocked.constEnd()) return false;
        if (source) *source = m_sources.value(it.value());
        return true;
    });
}

QStringList Blocklist::allowList() const {
    QStringList out;
    for (const QByteArray& a : m_allowed) out.append(QString::fromLatin1(a));
    out.sort();
    return out;
}

}  // namespace shadow
