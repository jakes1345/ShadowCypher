#include "Sockets.h"

#include <arpa/inet.h>
#include <cerrno>
#include <cstddef>
#include <cstring>
#include <linux/inet_diag.h>
#include <linux/netlink.h>
#include <linux/rtnetlink.h>
#include <linux/sock_diag.h>
#include <linux/tcp.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

namespace sky {

namespace {

bool inRange(const Address &a, std::initializer_list<uint8_t> prefix, int bits) {
    int i = 0;
    for (uint8_t want : prefix) {
        if (bits <= 0)
            break;
        const uint8_t mask = bits >= 8 ? 0xff : uint8_t(0xff << (8 - bits));
        if ((a.bytes[size_t(i)] & mask) != (want & mask))
            return false;
        bits -= 8;
        ++i;
    }
    return true;
}

// An IPv4 address a socket of the IPv6 family holds is written ::ffff:a.b.c.d.
Address plain(const Address &a) {
    static const uint8_t mapped[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff};
    if (!a.v6 || std::memcmp(a.bytes.data(), mapped, sizeof mapped) != 0)
        return a;
    Address four;
    std::memcpy(four.bytes.data(), a.bytes.data() + 12, 4);
    return four;
}

Address address(int family, const __be32 *words) {
    Address a;
    a.v6 = family == AF_INET6;
    std::memcpy(a.bytes.data(), words, a.v6 ? 16 : 4);
    return plain(a);
}

bool parse(const nlmsghdr *header, Socket *out) {
    if (header->nlmsg_len < NLMSG_LENGTH(sizeof(inet_diag_msg)))
        return false;
    const auto *message = static_cast<const inet_diag_msg *>(NLMSG_DATA(header));
    if (message->idiag_family != AF_INET && message->idiag_family != AF_INET6)
        return false;

    Socket s;
    s.state = message->idiag_state;
    s.uid = message->idiag_uid;
    s.inode = message->idiag_inode;
    s.cookie = uint64_t(message->id.idiag_cookie[0]) | uint64_t(message->id.idiag_cookie[1]) << 32;
    s.localPort = ntohs(message->id.idiag_sport);
    s.remotePort = ntohs(message->id.idiag_dport);
    s.local = address(message->idiag_family, message->id.idiag_src);
    s.remote = address(message->idiag_family, message->id.idiag_dst);

    int left = int(header->nlmsg_len) - int(NLMSG_LENGTH(sizeof(inet_diag_msg)));
    for (const rtattr *attribute = reinterpret_cast<const rtattr *>(message + 1);
         RTA_OK(attribute, left); attribute = RTA_NEXT(attribute, left)) {
        if (attribute->rta_type == INET_DIAG_PROTOCOL && RTA_PAYLOAD(attribute) >= 1) {
            s.protocol = *static_cast<const uint8_t *>(RTA_DATA(attribute));
        } else if (attribute->rta_type == INET_DIAG_INFO) {
            // Older kernels have a shorter tcp_info; the two counts came with 4.1.
            const size_t need = offsetof(tcp_info, tcpi_bytes_received) + sizeof(uint64_t);
            if (RTA_PAYLOAD(attribute) >= need) {
                tcp_info info;
                std::memcpy(&info, RTA_DATA(attribute), need);
                s.sent = info.tcpi_bytes_acked;
                s.received = info.tcpi_bytes_received;
                s.counted = true;
            }
        }
    }
    *out = s;
    return true;
}

std::string because(const char *what) {
    return std::string(what) + ": " + std::strerror(errno);
}

}   // namespace

Reach reachOf(const Address &address) {
    const Address a = plain(address);
    if (!a.v6) {
        if (inRange(a, {0}, 8) || inRange(a, {224}, 3))
            return Reach::Nowhere;      // 0.0.0.0/8, multicast, reserved and broadcast
        if (inRange(a, {127}, 8))
            return Reach::Here;
        if (inRange(a, {10}, 8) || inRange(a, {172, 16}, 12) || inRange(a, {192, 168}, 16)
            || inRange(a, {169, 254}, 16) || inRange(a, {100, 64}, 10))
            return Reach::Near;
        return Reach::Far;
    }
    static const std::array<uint8_t, 16> none{};
    if (a.bytes == none || a.bytes[0] == 0xff)
        return Reach::Nowhere;          // :: and multicast
    std::array<uint8_t, 16> loopback{};
    loopback[15] = 1;
    if (a.bytes == loopback)
        return Reach::Here;
    if (inRange(a, {0xfc}, 7) || inRange(a, {0xfe, 0x80}, 10))
        return Reach::Near;             // unique local and link-local
    return Reach::Far;
}

std::string text(const Address &address) {
    char buffer[INET6_ADDRSTRLEN] = "";
    inet_ntop(address.v6 ? AF_INET6 : AF_INET, address.bytes.data(), buffer, sizeof buffer);
    return buffer;
}

SocketTable::~SocketTable() {
    if (m_query >= 0)
        ::close(m_query);
    if (m_events >= 0)
        ::close(m_events);
}

bool SocketTable::open(std::string *why) {
    m_query = ::socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_SOCK_DIAG);
    if (m_query < 0) {
        *why = because("no socket to ask the kernel on");
        return false;
    }
    // Each listing has the kernel walk through its whole table of connections,
    // which is the larger part of what this program costs. A kernel without
    // IPv6 is not asked for IPv6 connections.
    const int six = ::socket(AF_INET6, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    m_six = six >= 0 || errno != EAFNOSUPPORT;
    if (six >= 0)
        ::close(six);
    // Asked once a second, the kernel must not be waited on for longer.
    timeval patience{2, 0};
    ::setsockopt(m_query, SOL_SOCKET, SO_RCVTIMEO, &patience, sizeof patience);

    // Endings are a convenience: a connection shorter than a second is only
    // seen through them. A kernel that will not send them leaves the rest.
    m_events = ::socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC | SOCK_NONBLOCK, NETLINK_SOCK_DIAG);
    if (m_events >= 0) {
        sockaddr_nl here{};
        here.nl_family = AF_NETLINK;
        here.nl_groups = 1u << (SKNLGRP_INET_TCP_DESTROY - 1) | 1u << (SKNLGRP_INET6_TCP_DESTROY - 1);
        if (::bind(m_events, reinterpret_cast<sockaddr *>(&here), sizeof here) < 0) {
            ::close(m_events);
            m_events = -1;
        }
    }
    return true;
}

bool SocketTable::dump(int family, int protocol, std::vector<Socket> *sockets,
                       std::vector<uint16_t> *listening, std::string *why) {
    struct {
        nlmsghdr header;
        inet_diag_req_v2 request;
    } ask{};
    ask.header.nlmsg_len = sizeof ask;
    ask.header.nlmsg_type = SOCK_DIAG_BY_FAMILY;
    ask.header.nlmsg_flags = NLM_F_REQUEST | NLM_F_DUMP;
    ask.header.nlmsg_seq = ++m_sequence;
    ask.request.sdiag_family = uint8_t(family);
    ask.request.sdiag_protocol = uint8_t(protocol);
    // A UDP socket that names its other end is "established"; one that does
    // not has no other end to show.
    ask.request.idiag_states = protocol == IPPROTO_TCP ? ~0u : 1u << StateEstablished;
    ask.request.idiag_ext = protocol == IPPROTO_TCP ? 1u << (INET_DIAG_INFO - 1) : 0;

    sockaddr_nl kernel{};
    kernel.nl_family = AF_NETLINK;
    if (::sendto(m_query, &ask, sizeof ask, 0, reinterpret_cast<sockaddr *>(&kernel), sizeof kernel) < 0) {
        *why = because("the kernel did not take the question");
        return false;
    }

    alignas(nlmsghdr) static char buffer[1 << 17];
    for (;;) {
        const ssize_t got = ::recv(m_query, buffer, sizeof buffer, 0);
        if (got < 0) {
            if (errno == EINTR)
                continue;
            *why = because("the kernel did not answer");
            return false;
        }
        int left = int(got);
        for (const nlmsghdr *header = reinterpret_cast<const nlmsghdr *>(buffer);
             NLMSG_OK(header, left); header = NLMSG_NEXT(header, left)) {
            if (header->nlmsg_seq != m_sequence)
                continue;               // the tail of an answer given up on earlier
            if (header->nlmsg_type == NLMSG_DONE)
                return true;
            if (header->nlmsg_type == NLMSG_ERROR) {
                const auto *error = static_cast<const nlmsgerr *>(NLMSG_DATA(header));
                // A kernel built without one of the families has nothing to list.
                if (error->error == -ENOENT || error->error == -EAFNOSUPPORT || error->error == -EINVAL)
                    return true;
                errno = -error->error;
                *why = because("the kernel refused to list sockets");
                return false;
            }
            Socket s;
            if (!parse(header, &s))
                continue;
            s.protocol = uint8_t(protocol);
            if (protocol == IPPROTO_TCP && s.state == StateListening) {
                listening->push_back(s.localPort);
                continue;
            }
            if (s.state == StateClosed || s.remotePort == 0)
                continue;
            sockets->push_back(s);
        }
    }
}

bool SocketTable::read(std::vector<Socket> *sockets, std::vector<uint16_t> *listening, std::string *why) {
    sockets->clear();
    listening->clear();
    for (int family : {AF_INET, AF_INET6}) {
        if (family == AF_INET6 && !m_six)
            continue;
        for (int protocol : {IPPROTO_TCP, IPPROTO_UDP})
            if (!dump(family, protocol, sockets, listening, why))
                return false;
    }
    return true;
}

void SocketTable::readEnded(std::vector<Socket> *ended) {
    ended->clear();
    if (m_events < 0)
        return;
    alignas(nlmsghdr) char buffer[1 << 15];
    for (;;) {
        const ssize_t got = ::recv(m_events, buffer, sizeof buffer, 0);
        if (got <= 0) {
            if (got < 0 && errno == EINTR)
                continue;
            // ENOBUFS: more ended than the socket could hold, and some were
            // lost. The next listing shows what is left either way.
            if (got < 0 && errno == ENOBUFS)
                continue;
            return;
        }
        int left = int(got);
        for (const nlmsghdr *header = reinterpret_cast<const nlmsghdr *>(buffer);
             NLMSG_OK(header, left); header = NLMSG_NEXT(header, left)) {
            Socket s;
            if (header->nlmsg_type != SOCK_DIAG_BY_FAMILY || !parse(header, &s))
                continue;
            if (s.protocol == 0)
                s.protocol = IPPROTO_TCP;
            if (s.protocol == IPPROTO_TCP && s.remotePort != 0)
                ended->push_back(s);
        }
    }
}

}   // namespace sky
