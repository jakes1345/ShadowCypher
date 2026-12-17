#include "DnsMessage.h"
#include <algorithm>

namespace shadow::dns {
namespace {

constexpr int     kHeader      = 12;
constexpr int     kMaxName     = 255;   // RFC 1035 2.3.4, wire form
constexpr int     kMaxJumps    = 64;
constexpr quint16 kClassIn     = 1;
constexpr quint16 kQr          = 0x8000;
constexpr quint16 kOpcodeMask  = 0x7800;
constexpr quint16 kAa          = 0x0400;
constexpr quint16 kTc          = 0x0200;
constexpr quint16 kRd          = 0x0100;
constexpr quint16 kRa          = 0x0080;
constexpr quint16 kCd          = 0x0010;
constexpr quint16 kEdnsSize    = 1232;  // the size DNS Flag Day 2020 settled on

quint16 u16(const QByteArray& w, int at) {
    return static_cast<quint16>((static_cast<quint8>(w[at]) << 8) | static_cast<quint8>(w[at + 1]));
}
quint32 u32(const QByteArray& w, int at) {
    return (static_cast<quint32>(u16(w, at)) << 16) | u16(w, at + 2);
}
void put16(QByteArray& w, int at, quint16 v) {
    w[at]     = static_cast<char>(v >> 8);
    w[at + 1] = static_cast<char>(v & 0xff);
}
void put32(QByteArray& w, int at, quint32 v) {
    put16(w, at, static_cast<quint16>(v >> 16));
    put16(w, at + 2, static_cast<quint16>(v & 0xffff));
}
void append16(QByteArray& w, quint16 v) {
    w.append(static_cast<char>(v >> 8));
    w.append(static_cast<char>(v & 0xff));
}
void append32(QByteArray& w, quint32 v) {
    append16(w, static_cast<quint16>(v >> 16));
    append16(w, static_cast<quint16>(v & 0xffff));
}

QByteArray header(quint16 id, quint16 flags, quint16 qd, quint16 an, quint16 ns, quint16 ar) {
    QByteArray h;
    h.reserve(kHeader);
    append16(h, id);
    append16(h, flags);
    append16(h, qd);
    append16(h, an);
    append16(h, ns);
    append16(h, ar);
    return h;
}

// An EDNS OPT pseudo-record with no options: root name, type 41, our UDP size.
QByteArray optRecord() {
    QByteArray r;
    r.append('\0');
    append16(r, OPT);
    append16(r, kEdnsSize);
    append32(r, 0);
    append16(r, 0);
    return r;
}

// The flags of a reply to q: same opcode, RD and CD copied, recursion available.
quint16 replyFlags(const Query& q, quint8 rcode, bool authoritative) {
    quint16 f = kQr | (q.flags & kOpcodeMask) | (q.flags & kRd) | (q.flags & kCd) | kRa;
    if (authoritative) f |= kAa;
    return static_cast<quint16>(f | (rcode & 0x0f));
}

struct Record {
    int     start = 0;   // offset of the record's name
    quint16 type = 0;
    quint16 rclass = 0;
    int     ttlAt = 0;   // offset of the TTL field
    int     rdata = 0;   // offset of the data
    int     rdlength = 0;
};

// Reads one resource record at offset; sets offset past it.
std::optional<Record> readRecord(const QByteArray& w, int& offset) {
    Record r;
    r.start = offset;
    int end = 0;
    if (!readName(w, offset, end)) return std::nullopt;
    if (end + 10 > w.size()) return std::nullopt;
    r.type     = u16(w, end);
    r.rclass   = u16(w, end + 2);
    r.ttlAt    = end + 4;
    r.rdlength = u16(w, end + 8);
    r.rdata    = end + 10;
    if (r.rdata + r.rdlength > w.size()) return std::nullopt;
    offset = r.rdata + r.rdlength;
    return r;
}

// Skips the question section; returns the offset after it.
std::optional<int> skipQuestions(const QByteArray& w, int count) {
    int at = kHeader;
    for (int i = 0; i < count; ++i) {
        int end = 0;
        if (!readName(w, at, end)) return std::nullopt;
        if (end + 4 > w.size()) return std::nullopt;
        at = end + 4;
    }
    return at;
}

// Every record after the questions, or nothing if any of them is malformed.
std::optional<QList<Record>> records(const QByteArray& w) {
    if (w.size() < kHeader) return std::nullopt;
    const auto after = skipQuestions(w, u16(w, 4));
    if (!after) return std::nullopt;
    const int total = u16(w, 6) + u16(w, 8) + u16(w, 10);
    QList<Record> out;
    int at = *after;
    for (int i = 0; i < total; ++i) {
        const auto r = readRecord(w, at);
        if (!r) return std::nullopt;
        out.append(*r);
    }
    return out;
}

}  // namespace

std::optional<QByteArray> readName(const QByteArray& wire, int offset, int& end) {
    QByteArray name;
    int  at        = offset;
    int  wireLen   = 0;
    int  jumps     = 0;
    bool jumped    = false;
    int  lowest    = offset;   // a pointer must lead strictly before everything read so far
    while (true) {
        if (at < 0 || at >= wire.size()) return std::nullopt;
        const quint8 len = static_cast<quint8>(wire[at]);
        if ((len & 0xc0) == 0xc0) {
            if (at + 1 >= wire.size()) return std::nullopt;
            const int target = ((len & 0x3f) << 8) | static_cast<quint8>(wire[at + 1]);
            if (!jumped) end = at + 2;
            if (target >= lowest || ++jumps > kMaxJumps) return std::nullopt;
            jumped = true;
            lowest = target;
            at     = target;
            continue;
        }
        if (len & 0xc0) return std::nullopt;   // 01 and 10 label types are not in use
        if (len == 0) {
            if (!jumped) end = at + 1;
            break;
        }
        if (at + 1 + len > wire.size()) return std::nullopt;
        wireLen += len + 1;
        if (wireLen + 1 > kMaxName) return std::nullopt;
        if (!name.isEmpty()) name.append('.');
        for (int i = 0; i < len; ++i) {
            char c = wire[at + 1 + i];
            if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
            name.append(c);
        }
        at += 1 + len;
    }
    return name;
}

std::optional<Query> parseQuery(const QByteArray& wire) {
    if (wire.size() < kHeader) return std::nullopt;
    Query q;
    q.id    = u16(wire, 0);
    q.flags = u16(wire, 2);
    if (q.flags & kQr) return std::nullopt;               // a reply, not a query
    if ((q.flags & kOpcodeMask) != 0) return std::nullopt; // only standard queries
    if (u16(wire, 4) != 1) return std::nullopt;
    int end = 0;
    const auto name = readName(wire, kHeader, end);
    if (!name || end + 4 > wire.size()) return std::nullopt;
    q.name        = *name;
    q.type        = u16(wire, end);
    q.qclass      = u16(wire, end + 2);
    q.questionEnd = end + 4;

    // The rest: normally just an EDNS OPT record in the additional section.
    const int total = u16(wire, 6) + u16(wire, 8) + u16(wire, 10);
    int at = q.questionEnd;
    for (int i = 0; i < total; ++i) {
        const auto r = readRecord(wire, at);
        if (!r) return std::nullopt;
        if (r->type == OPT) {
            q.edns    = true;
            q.udpSize = std::clamp<quint16>(r->rclass, 512, 4096);
        }
    }
    q.wire = wire;
    return q;
}

QByteArray blockedResponse(const Query& q, quint32 ttl) {
    const QByteArray question = q.wire.mid(kHeader, q.questionEnd - kHeader);
    const bool address = q.qclass == kClassIn && (q.type == A || q.type == AAAA);
    QByteArray out = header(q.id, replyFlags(q, NoError, true), 1, address ? 1 : 0, 0, q.edns ? 1 : 0);
    out += question;
    if (address) {
        append16(out, 0xc000 | kHeader);   // the name in the question
        append16(out, q.type);
        append16(out, kClassIn);
        append32(out, ttl);
        const int size = q.type == A ? 4 : 16;
        append16(out, static_cast<quint16>(size));
        out.append(QByteArray(size, '\0'));
    }
    if (q.edns) out += optRecord();
    return out;
}

QByteArray errorResponse(const Query& q, Rcode rcode) {
    QByteArray out = header(q.id, replyFlags(q, rcode, false), 1, 0, 0, q.edns ? 1 : 0);
    out += q.wire.mid(kHeader, q.questionEnd - kHeader);
    if (q.edns) out += optRecord();
    return out;
}

QByteArray formatErrorFor(const QByteArray& wire) {
    if (wire.size() < 4) return {};
    const quint16 flags = u16(wire, 2);
    if (flags & kQr) return {};   // never answer a reply: that is how loops start
    return header(u16(wire, 0), kQr | (flags & kOpcodeMask) | (flags & kRd) | kRa | FormErr, 0, 0, 0, 0);
}

std::optional<quint32> minimumTtl(const QByteArray& response) {
    const auto recs = records(response);
    if (!recs) return std::nullopt;
    const int answers = u16(response, 6);
    std::optional<quint32> best;
    auto take = [&best](quint32 v) { if (!best || v < *best) best = v; };
    for (int i = 0; i < recs->size(); ++i) {
        const Record& r = recs->at(i);
        if (r.type == OPT) continue;
        if (answers == 0) {
            // A negative answer is cached for the lesser of the SOA's own TTL and its MINIMUM.
            if (r.type != SOA) continue;
            int end = 0;
            if (!readName(response, r.rdata, end)) return std::nullopt;
            int end2 = 0;
            if (!readName(response, end, end2)) return std::nullopt;
            if (end2 + 20 > r.rdata + r.rdlength) return std::nullopt;
            take(std::min(u32(response, r.ttlAt), u32(response, end2 + 16)));
            continue;
        }
        take(u32(response, r.ttlAt));
    }
    return best;
}

QByteArray withAgedTtls(const QByteArray& response, quint32 elapsed, quint16 id) {
    const auto recs = records(response);
    if (!recs) return {};
    QByteArray out = response;
    for (const Record& r : *recs) {
        if (r.type == OPT) continue;   // its "TTL" is the extended RCODE and flags
        const quint32 ttl = u32(out, r.ttlAt);
        put32(out, r.ttlAt, ttl > elapsed ? ttl - elapsed : 0);
    }
    put16(out, 0, id);
    return out;
}

void setId(QByteArray& wire, quint16 id) {
    if (wire.size() >= 2) put16(wire, 0, id);
}

int rcodeOf(const QByteArray& response) {
    return response.size() < 4 ? -1 : (u16(response, 2) & 0x0f);
}

QByteArray truncatedFor(const QByteArray& response, int maxSize) {
    if (response.size() <= maxSize) return response;
    const int questions = response.size() >= kHeader ? u16(response, 4) : 0;
    const auto after = response.size() >= kHeader ? skipQuestions(response, questions) : std::nullopt;
    if (!after) return {};
    QByteArray out = header(u16(response, 0), u16(response, 2) | kTc,
                            static_cast<quint16>(questions), 0, 0, 0);
    out += response.mid(kHeader, *after - kHeader);
    return out.size() <= maxSize ? out : QByteArray();
}

QByteArray encodeName(const QByteArray& name) {
    QByteArray out;
    if (!name.isEmpty()) {
        for (const QByteArray& label : name.split('.')) {
            if (label.isEmpty() || label.size() > 63) return {};
            out.append(static_cast<char>(label.size()));
            out += label;
        }
    }
    out.append('\0');
    return out.size() > kMaxName ? QByteArray() : out;
}

QByteArray buildQuery(quint16 id, const QByteArray& name, quint16 type, bool edns) {
    const QByteArray encoded = encodeName(name);
    if (encoded.isEmpty()) return {};
    QByteArray out = header(id, kRd, 1, 0, 0, edns ? 1 : 0);
    out += encoded;
    append16(out, type);
    append16(out, kClassIn);
    if (edns) out += optRecord();
    return out;
}

}  // namespace shadow::dns

namespace shadow::dns {

QList<QByteArray> cnameTargets(const QByteArray& response) {
    QList<QByteArray> out;
    const auto recs = records(response);
    if (!recs) return out;
    const int answers = u16(response, 6);
    for (int i = 0; i < answers && i < recs->size(); ++i) {
        const Record& r = recs->at(i);
        if (r.type != CNAME) continue;
        int end = 0;
        if (const auto target = readName(response, r.rdata, end)) out.append(*target);
    }
    return out;
}

bool answersQuestion(const QByteArray& response, const QByteArray& name, quint16 type) {
    if (response.size() < kHeader || !(u16(response, 2) & kQr) || u16(response, 4) != 1) return false;
    int end = 0;
    const auto asked = readName(response, kHeader, end);
    return asked && *asked == name && end + 4 <= response.size() && u16(response, end) == type;
}

}  // namespace shadow::dns
