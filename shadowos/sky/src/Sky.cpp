#include "Sky.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <netinet/in.h>

namespace sky {

namespace {

constexpr double LanternLingers = 20;   // seconds a program stays after its last connection
constexpr size_t GlimpsesALook = 24;    // a port scan is thousands of them; the picture takes a few
constexpr double DimsAfter = 8;         // seconds a thread stays as bright as it was when it carries less

uint64_t rotl(uint64_t x, int b) { return x << b | x >> (64 - b); }

uint64_t le64(const uint8_t *p) {
    uint64_t v = 0;
    for (int i = 7; i >= 0; --i)
        v = v << 8 | p[i];
    return v;
}

// SipHash-2-4 (Aumasson and Bernstein, 2012): a keyed hash whose output tells
// nothing about the key or about other inputs.
uint64_t siphash(const uint8_t key[16], const uint8_t *in, size_t length) {
    const uint64_t k0 = le64(key), k1 = le64(key + 8);
    uint64_t v0 = 0x736f6d6570736575ULL ^ k0, v1 = 0x646f72616e646f6dULL ^ k1;
    uint64_t v2 = 0x6c7967656e657261ULL ^ k0, v3 = 0x7465646279746573ULL ^ k1;
    const auto round = [&] {
        v0 += v1; v1 = rotl(v1, 13); v1 ^= v0; v0 = rotl(v0, 32);
        v2 += v3; v3 = rotl(v3, 16); v3 ^= v2;
        v0 += v3; v3 = rotl(v3, 21); v3 ^= v0;
        v2 += v1; v1 = rotl(v1, 17); v1 ^= v2; v2 = rotl(v2, 32);
    };
    const uint8_t *end = in + (length - length % 8);
    for (; in != end; in += 8) {
        const uint64_t m = le64(in);
        v3 ^= m; round(); round(); v0 ^= m;
    }
    uint64_t last = uint64_t(length) << 56;
    for (size_t i = 0; i < length % 8; ++i)
        last |= uint64_t(in[i]) << (8 * i);
    v3 ^= last; round(); round(); v0 ^= last;
    v2 ^= 0xff; round(); round(); round(); round();
    return v0 ^ v1 ^ v2 ^ v3;
}

double unit(uint32_t v) { return double(v) / 4294967296.0; }

int levelOf(double rate) {
    if (rate < 64)
        return 0;
    if (rate < 8192)
        return 1;
    if (rate < 262144)
        return 2;
    return 3;
}

bool has(std::initializer_list<uint16_t> ports, uint16_t port) {
    return std::find(ports.begin(), ports.end(), port) != ports.end();
}

struct Fnv {
    uint64_t value = 0xcbf29ce484222325ULL;
    void add(const void *data, size_t length) {
        const auto *bytes = static_cast<const uint8_t *>(data);
        for (size_t i = 0; i < length; ++i)
            value = (value ^ bytes[i]) * 0x100000001b3ULL;
    }
    template <typename T> void add(T v) { add(&v, sizeof v); }
};

}   // namespace

Mode modeNamed(const std::string &name) {
    if (name == "privacy")
        return Mode::Privacy;
    if (name == "ghost")
        return Mode::Ghost;
    if (name == "dev")
        return Mode::Dev;
    if (name == "gaming")
        return Mode::Gaming;
    if (name == "pentest")
        return Mode::Pentest;
    return Mode::Normal;
}

Seal sealOf(uint8_t protocol, uint16_t port) {
    if (protocol == IPPROTO_UDP) {
        if (has({443, 500, 853, 1194, 4500, 51820}, port))
            return Seal::Sealed;        // QUIC, IPsec, DNS over QUIC, OpenVPN, WireGuard
        if (has({53, 67, 68, 69, 123, 137, 138, 161, 1900, 5353}, port))
            return Seal::Open;
        return Seal::Unknown;
    }
    if (has({22, 443, 465, 563, 636, 853, 989, 990, 992, 993, 994, 995, 5061, 5223, 6697, 8443, 8883, 9001, 9443}, port))
        return Seal::Sealed;
    if (has({20, 21, 23, 53, 69, 70, 79, 80, 110, 119, 143, 389, 513, 514, 1883, 6667, 8000, 8008, 8080, 8888, 11211}, port))
        return Seal::Open;
    return Seal::Unknown;
}

Sky::Sky(const std::array<uint8_t, 16> &key, uint32_t torUid) : m_key(key), m_torUid(torUid) {}

uint64_t Sky::mix(uint64_t tag, const uint8_t *data, size_t length) const {
    uint8_t message[17];
    message[0] = uint8_t(tag);
    std::memcpy(message + 1, data, length);
    return siphash(m_key.data(), message, length + 1);
}

Place Sky::placeOf(const Address &address, Reach reach) const {
    const size_t whole = address.v6 ? 16 : 4;
    const uint64_t own = mix(address.v6 ? 'H' : 'h', address.bytes.data(), whole);
    if (reach == Reach::Near)
        return {0.08 + 0.84 * unit(uint32_t(own)), 1.0};

    // Hosts of one network gather round one point, so that a service spread
    // over many machines shows as a cluster and not as scattered strangers.
    const uint64_t network = mix(address.v6 ? 'N' : 'n', address.bytes.data(), address.v6 ? 4 : 2);
    const double cx = 0.07 + 0.86 * unit(uint32_t(network));
    const double cy = 0.06 + 0.86 * unit(uint32_t(network >> 32));
    const double angle = 6.283185307179586 * unit(uint32_t(own));
    const double radius = 0.05 * std::sqrt(unit(uint32_t(own >> 32)));
    return {std::clamp(cx + radius * std::cos(angle), 0.015, 0.985),
            std::clamp(cy + 2.4 * radius * std::sin(angle), 0.02, 0.98)};
}

void Sky::look(double now, const std::vector<Socket> &sockets, const std::vector<uint16_t> &listening,
               const std::vector<Socket> &ended, const Namer &nameOf, Mode mode) {
    const bool first = m_now == 0;
    const double step = first ? 0 : std::max(now - m_now, 1e-3);
    m_now = now;
    m_mode = mode;
    const bool tor = throughTor(mode);

    std::vector<uint16_t> listens = listening;
    std::sort(listens.begin(), listens.end());
    const auto listensOn = [&](uint16_t port) { return std::binary_search(listens.begin(), listens.end(), port); };

    struct Tally {
        int live = 0;
        int direct = 0;
        bool open = false;
        bool inbound = false;
        bool guard = false;
        uint64_t carried = 0;
    };
    std::map<Address, Tally> tallies;
    std::map<std::string, int> holding;
    std::map<uint64_t, Link> links;

    for (const Socket &s : sockets) {
        const Reach reach = reachOf(s.remote);
        // Both ends at one address: the machine is talking to itself, by the
        // address the network knows it by instead of the loopback's.
        if ((reach != Reach::Far && reach != Reach::Near) || s.local == s.remote)
            continue;
        // A socket no process holds is one the kernel is still closing.
        if (s.inode == 0)
            continue;
        const bool tcp = s.protocol == IPPROTO_TCP;
        const bool inbound = tcp && listensOn(s.localPort);

        Link link;
        const auto before = m_links.find(s.cookie);
        if (before != m_links.end() && before->second.host == s.remote) {
            link = before->second;
            link.fresh = false;
        } else {
            link.host = s.remote;
            link.born = now;
        }
        link.inbound = inbound;
        link.datagram = !tcp;
        link.guard = tor && s.uid == m_torUid && reach == Reach::Far && !inbound;
        link.veiled = tor && !link.guard && tcp && reach == Reach::Far && !inbound;
        // UDP has no handshake to wait for. In a mode that runs through Tor
        // the firewall lets none of it out, so there it never arrives.
        link.reaching = tcp ? s.state == StateReaching : tor && reach == Reach::Far;
        link.seal = link.guard ? Seal::Sealed : sealOf(s.protocol, inbound ? s.localPort : s.remotePort);
        if (link.guard)
            link.program = "tor";
        else if (link.program.empty())
            link.program = nameOf(s.uid, s.inode);

        uint64_t carried = 0;
        if (s.counted) {
            if (link.counted && !link.fresh) {
                const uint64_t up = s.sent >= link.sent ? s.sent - link.sent : 0;
                const uint64_t down = s.received >= link.received ? s.received - link.received : 0;
                link.up = link.up * 0.4 + double(up) / step * 0.6;
                link.down = link.down * 0.4 + double(down) / step * 0.6;
                carried = up + down;
            } else if (!first) {
                // A connection made since the last look: all it has carried, it carried while watched.
                carried = s.sent + s.received;
                link.up = step > 0 ? double(s.sent) / step * 0.6 : 0;
                link.down = step > 0 ? double(s.received) / step * 0.6 : 0;
            }
            link.sent = s.sent;
            link.received = s.received;
            link.counted = true;
        }
        // A thread brightens at once and dims slowly. What a connection carries
        // comes in bursts, and the picture is not to be drawn again for each.
        const int asked = link.reaching ? 0 : link.datagram ? 1 : levelOf(link.up + link.down);
        if (asked >= link.level || link.reaching) {
            link.level = asked;
            link.steady = now;
        } else if (now - link.steady > DimsAfter) {
            --link.level;
            link.steady = now;
        }

        Tally &tally = tallies[link.host];
        ++tally.live;
        tally.direct += link.veiled ? 0 : 1;
        tally.open |= link.seal == Seal::Open && !link.veiled;
        tally.inbound |= inbound;
        tally.guard |= link.guard;
        tally.carried += carried;
        // A connection whose program cannot be named hangs from the machine's own light.
        if (!link.guard && !link.program.empty())
            ++holding[link.program];
        links.emplace(s.cookie, std::move(link));
    }

    // What came and went in between. A connection the last look showed is not
    // news: its link simply is not there any more.
    for (const Socket &s : ended) {
        if (m_glimpses.size() >= GlimpsesALook)
            break;
        if (m_links.count(s.cookie) || links.count(s.cookie))
            continue;
        const Reach reach = reachOf(s.remote);
        if ((reach != Reach::Far && reach != Reach::Near) || s.local == s.remote)
            continue;
        Glimpse glimpse;
        glimpse.host = s.remote;
        glimpse.reach = reach;
        glimpse.place = placeOf(s.remote, reach);
        glimpse.inbound = listensOn(s.localPort);
        glimpse.seal = sealOf(IPPROTO_TCP, glimpse.inbound ? s.localPort : s.remotePort);
        // The first byte acknowledged is the handshake's own.
        glimpse.answered = s.sent > 0 || s.received > 0;
        glimpse.veiled = tor && reach == Reach::Far && !glimpse.inbound;
        m_glimpses.push_back(glimpse);
        if (glimpse.answered && !glimpse.veiled) {
            Tally &tally = tallies[s.remote];
            tally.carried += s.sent + s.received;
            tally.open |= glimpse.seal == Seal::Open;
            tally.inbound |= glimpse.inbound;
        }
    }

    m_links = std::move(links);

    for (const auto &[address, tally] : tallies) {
        auto found = m_hosts.find(address);
        if (found == m_hosts.end()) {
            Host host;
            host.reach = reachOf(address);
            host.place = placeOf(address, host.reach);
            found = m_hosts.emplace(address, host).first;
        }
        Host &host = found->second;
        host.live = tally.live;
        host.lastLive = now;
        host.carried += tally.carried;
        host.open = tally.open;
        host.inbound = tally.inbound;
        host.guard = tally.guard;
        host.veiled = tally.live > 0 && tally.direct == 0;
    }
    for (auto host = m_hosts.begin(); host != m_hosts.end();) {
        if (!tallies.count(host->first))
            host->second.live = 0;
        // Ghost mode keeps no record of where the machine has been, on the
        // screen either.
        const bool forgotten = host->second.live == 0
            && (mode == Mode::Ghost || now - host->second.lastLive > Afterglow);
        host = forgotten ? m_hosts.erase(host) : std::next(host);
    }

    for (const auto &[name, count] : holding) {
        auto found = m_programs.find(name);
        if (found == m_programs.end()) {
            Program program;
            program.arrived = ++m_arrivals;
            found = m_programs.emplace(name, program).first;
        }
        found->second.live = count;
        found->second.lastLive = now;
    }
    for (auto program = m_programs.begin(); program != m_programs.end();) {
        if (!holding.count(program->first))
            program->second.live = 0;
        const bool gone = program->second.live == 0 && now - program->second.lastLive > LanternLingers;
        program = gone ? m_programs.erase(program) : std::next(program);
    }
}

void Sky::rest(Mode mode) {
    m_mode = mode;
    m_now = 0;
    m_hosts.clear();
    m_programs.clear();
    m_links.clear();
    m_glimpses.clear();
}

std::vector<Glimpse> Sky::takeGlimpses() {
    std::vector<Glimpse> taken;
    taken.swap(m_glimpses);
    return taken;
}

double Sky::faded(const Host &host) const {
    if (host.live > 0)
        return 0;
    return std::clamp((m_now - host.lastLive) / Afterglow, 0.0, 1.0);
}

uint64_t Sky::face() const {
    Fnv f;
    f.add(int(m_mode));
    for (const auto &[address, host] : m_hosts) {
        f.add(address.bytes.data(), 16);
        f.add(host.live > 0);
        f.add(int(faded(host) * 6));
        f.add(host.carried == 0 ? 0 : int(std::log10(double(host.carried))));
        f.add(host.open);
        f.add(host.inbound);
        f.add(host.guard);
        f.add(host.veiled);
    }
    for (const auto &[name, program] : m_programs) {
        f.add(name.data(), name.size());
        f.add(program.arrived);
    }
    for (const auto &[cookie, link] : m_links) {
        f.add(cookie);
        f.add(link.level);
        f.add(link.reaching);
        f.add(link.veiled);
        f.add(link.guard);
        f.add(int(link.seal));
        f.add(link.program.data(), link.program.size());
    }
    return f.value;
}

}   // namespace sky
