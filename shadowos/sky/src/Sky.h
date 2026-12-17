// What the picture is of: the places this machine is connected to, the
// programs that hold the connections, and the connections between them.
//
// Nothing here is invented. A host exists because a socket names it, a
// program because it holds one, a link because the kernel lists it. What has
// gone is forgotten after a while, and nothing is written to disk.
#pragma once

#include "Sockets.h"

#include <array>
#include <cstdint>
#include <functional>
#include <map>
#include <string>
#include <vector>

namespace sky {

enum class Mode { Normal, Privacy, Ghost, Dev, Gaming, Pentest };
Mode modeNamed(const std::string &name);
// In these two the firewall lets nothing out except through Tor.
inline bool throughTor(Mode mode) { return mode == Mode::Privacy || mode == Mode::Ghost; }

// Whether what a connection carries can be read on the way. Judged by the
// port alone, which is a convention and not a proof: the picture says
// "port 80", not "somebody is reading this".
enum class Seal { Sealed, Open, Unknown };
Seal sealOf(uint8_t protocol, uint16_t port);

struct Place {
    double x = 0;       // 0 at the left of the sky, 1 at the right
    double y = 0;       // 0 at the top of the sky, 1 just above the horizon
};

struct Host {
    Reach reach = Reach::Far;
    Place place;            // a near host only has x: it sits on the shore
    int live = 0;           // connections to it right now
    double lastLive = 0;
    uint64_t carried = 0;   // bytes, both ways, while this program watched
    bool open = false;      // some connection to it is in the clear
    bool inbound = false;   // it connected to this machine, not the other way
    bool guard = false;     // Tor's own way out, in a mode that runs through Tor
    bool veiled = false;    // reached only through Tor: it cannot see this machine
};

struct Program {
    int live = 0;
    double lastLive = 0;
    uint64_t arrived = 0;   // order of first appearance
};

struct Link {
    Address host;
    std::string program;
    Seal seal = Seal::Unknown;
    bool inbound = false;
    bool datagram = false;  // UDP: the kernel keeps no count of what it carries
    bool reaching = false;  // asked, and no answer yet
    bool guard = false;
    bool veiled = false;
    bool counted = false;
    uint64_t sent = 0;
    uint64_t received = 0;
    double up = 0;          // bytes a second, smoothed
    double down = 0;
    int level = 0;          // 0 quiet .. 3 busy
    double steady = 0;      // when it last carried as much as its level says
    double born = 0;
    bool fresh = true;      // first seen in the latest look
};

// A connection that began and ended between two looks.
struct Glimpse {
    Address host;
    Reach reach = Reach::Far;
    Place place;
    Seal seal = Seal::Unknown;
    bool inbound = false;
    bool answered = false;  // false: nothing ever came back
    bool veiled = false;
};

class Sky {
public:
    // The key scatters the hosts over the sky. With another key the same
    // hosts land elsewhere, so a picture of one machine's sky says nothing
    // to somebody who does not hold that machine's key.
    explicit Sky(const std::array<uint8_t, 16> &key, uint32_t torUid = uint32_t(-1));

    using Namer = std::function<std::string(uint32_t uid, uint32_t inode)>;

    // Take a new look. `now` is in seconds and only ever grows.
    void look(double now, const std::vector<Socket> &sockets, const std::vector<uint16_t> &listening,
              const std::vector<Socket> &ended, const Namer &nameOf, Mode mode);

    const std::map<Address, Host> &hosts() const { return m_hosts; }
    const std::map<std::string, Program> &programs() const { return m_programs; }
    const std::map<uint64_t, Link> &links() const { return m_links; }
    std::vector<Glimpse> takeGlimpses();
    // Stop watching: forget everything, as if nothing had been looked at yet.
    void rest(Mode mode);
    Mode mode() const { return m_mode; }
    double now() const { return m_now; }

    // How long a host that has gone quiet stays in the sky, fading.
    static constexpr double Afterglow = 900;
    // How far through its afterglow a quiet host is: 0 just gone .. 1 forgotten.
    double faded(const Host &host) const;

    // A number that changes whenever the still part of the picture would.
    uint64_t face() const;

    Place placeOf(const Address &address, Reach reach) const;

private:
    uint64_t mix(uint64_t tag, const uint8_t *data, size_t length) const;

    std::array<uint8_t, 16> m_key;
    uint32_t m_torUid;
    Mode m_mode = Mode::Normal;
    double m_now = 0;
    uint64_t m_arrivals = 0;
    std::map<Address, Host> m_hosts;
    std::map<std::string, Program> m_programs;
    std::map<uint64_t, Link> m_links;
    std::vector<Glimpse> m_glimpses;
};

}   // namespace sky
