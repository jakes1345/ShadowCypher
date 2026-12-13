// What this machine is connected to, as the kernel tells any user who asks.
//
// The kernel answers two questions on a NETLINK_SOCK_DIAG socket, and neither
// needs a privilege: "list the sockets" and "tell me when one is destroyed".
// That is all this program knows about the network. It sends nothing, opens
// no connection of its own and looks no name up.
#pragma once

#include <array>
#include <cstdint>
#include <string>
#include <vector>

namespace sky {

struct Address {
    bool v6 = false;
    std::array<uint8_t, 16> bytes{};    // an IPv4 address is the first four

    bool operator==(const Address &other) const { return v6 == other.v6 && bytes == other.bytes; }
    bool operator<(const Address &other) const {
        return v6 != other.v6 ? v6 < other.v6 : bytes < other.bytes;
    }
};

// Where an address is, as far as this machine is concerned.
enum class Reach {
    Nowhere,    // unspecified, multicast or broadcast: no one place
    Here,       // this machine itself
    Near,       // the network the machine sits in: private and link-local ranges
    Far,        // anywhere else
};
Reach reachOf(const Address &address);

// "192.0.2.7" or "2001:db8::7": for this program's own diagnostics only. The
// picture never shows an address.
std::string text(const Address &address);

struct Socket {
    uint64_t cookie = 0;        // the kernel's own number for the socket
    uint8_t protocol = 0;       // IPPROTO_TCP or IPPROTO_UDP
    uint8_t state = 0;          // one of the kernel's TCP states
    uint32_t uid = 0;
    uint32_t inode = 0;
    uint16_t localPort = 0;
    uint16_t remotePort = 0;
    Address local;
    Address remote;
    bool counted = false;       // sent and received are known: TCP
    uint64_t sent = 0;          // bytes the other side has acknowledged
    uint64_t received = 0;
};

// The kernel's TCP states this program tells apart.
inline constexpr uint8_t StateEstablished = 1;
inline constexpr uint8_t StateReaching = 2;     // asked, and not yet answered
inline constexpr uint8_t StateClosed = 7;
inline constexpr uint8_t StateListening = 10;

class SocketTable {
public:
    SocketTable() = default;
    ~SocketTable();
    SocketTable(const SocketTable &) = delete;
    SocketTable &operator=(const SocketTable &) = delete;

    bool open(std::string *why);

    // Every TCP connection and every connected UDP socket there is right now,
    // and the TCP ports something on this machine listens on.
    bool read(std::vector<Socket> *sockets, std::vector<uint16_t> *listening, std::string *why);

    // Readable when TCP connections have ended since readEnded was last called.
    int endedFd() const { return m_events; }
    // The connections that ended, each with its final counts. Who owned one is
    // not in what the kernel sends.
    void readEnded(std::vector<Socket> *ended);

private:
    bool dump(int family, int protocol, std::vector<Socket> *sockets,
              std::vector<uint16_t> *listening, std::string *why);

    int m_query = -1;
    int m_events = -1;
    bool m_six = true;          // the kernel has IPv6
    uint32_t m_sequence = 0;
};

}   // namespace sky
