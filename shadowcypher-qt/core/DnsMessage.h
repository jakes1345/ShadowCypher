#pragma once
#include <QByteArray>
#include <QList>
#include <QtGlobal>
#include <optional>

namespace shadow::dns {

// The parts of the DNS wire format (RFC 1035) the blocker needs: read a query,
// answer it itself when its name is blocked, and read the TTLs of an answer
// from upstream so it can be cached. It never trusts a length or a pointer in
// a message: everything is bounds-checked, and a malformed message is refused
// rather than half read.

enum Type : quint16 {
    A = 1, NS = 2, CNAME = 5, SOA = 6, PTR = 12, MX = 15, TXT = 16,
    AAAA = 28, SRV = 33, OPT = 41, SVCB = 64, HTTPS = 65, ANY = 255,
};

enum Rcode : quint8 { NoError = 0, FormErr = 1, ServFail = 2, NxDomain = 3, NotImp = 4, Refused = 5 };

struct Query {
    quint16    id = 0;
    quint16    flags = 0;
    QByteArray name;        // lower case, without the final dot; empty for the root
    quint16    type = 0;
    quint16    qclass = 0;
    int        questionEnd = 0;  // offset just past the question
    quint16    udpSize = 512;    // what the asker can take over UDP: 512, or its EDNS size
    bool       edns = false;
    QByteArray wire;            // the whole message as received
};

// A standard query with exactly one question, or nothing. Names may use
// compression pointers; loops, pointers forward of themselves and labels that
// run past the end are all refused.
std::optional<Query> parseQuery(const QByteArray& wire);

// Reads a name at offset, following compression pointers. On success sets end
// to the offset just past the name where it started (not where a pointer led).
std::optional<QByteArray> readName(const QByteArray& wire, int offset, int& end);

// The answer for a blocked name: A gets 0.0.0.0 and AAAA gets ::, so the app
// fails at once instead of waiting; anything else gets an empty answer. The
// TTL is short so unblocking takes effect quickly.
QByteArray blockedResponse(const Query& q, quint32 ttl = 60);

// A reply with no records and the given code: SERVFAIL, REFUSED, NXDOMAIN.
QByteArray errorResponse(const Query& q, Rcode rcode);

// For a query that could not be parsed: echoes the ID and opcode and says
// FORMERR, if the message is long enough to have an ID at all.
QByteArray formatErrorFor(const QByteArray& wire);

// The smallest TTL among the answer, authority and additional records, leaving
// out the EDNS OPT pseudo-record; for an answer with no records, the SOA
// minimum from the authority section (RFC 2308). Nothing for a malformed
// message or one with nothing to go on.
std::optional<quint32> minimumTtl(const QByteArray& response);

// The same response with every record's TTL reduced by elapsed seconds (never
// below zero) and the ID set to id. Empty if the message is malformed.
QByteArray withAgedTtls(const QByteArray& response, quint32 elapsed, quint16 id);

// The names a response's answer section says are aliases (CNAME targets), in order.
QList<QByteArray> cnameTargets(const QByteArray& response);

// Whether a response's question is for name and type: a reply to some other
// question is not used, whatever sent it.
bool answersQuestion(const QByteArray& response, const QByteArray& name, quint16 type);

// Sets the ID of a message in place.
void setId(QByteArray& wire, quint16 id);

// The response code in a reply's header.
int rcodeOf(const QByteArray& response);

// What fits in a UDP reply of maxSize: the reply itself, or its header and
// question with the TC bit set, so the asker retries over TCP (RFC 1035 4.2.1).
QByteArray truncatedFor(const QByteArray& response, int maxSize);

// The wire form of a name: "ads.example.com" → 3ads7example3com0.
QByteArray encodeName(const QByteArray& name);

// A query for name and type with the given ID, recursion desired; edns adds an
// OPT record advertising a 1232-byte UDP size.
QByteArray buildQuery(quint16 id, const QByteArray& name, quint16 type, bool edns = false);

}  // namespace shadow::dns
