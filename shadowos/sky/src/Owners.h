// Which program holds a socket.
//
// For the user's own programs that is the name of the program file, found by
// matching the socket's number against what each of their processes has open.
// Another account's processes cannot be looked into, so its sockets go by the
// account's name: "root", "tor".
#pragma once

#include <cstdint>
#include <string>
#include <unordered_map>

namespace sky {

class Owners {
public:
    Owners();

    // Look at this user's processes again. Cheap enough for once a second,
    // and only worth doing when a socket has turned up that is not known yet.
    void look();

    // The name to show for a socket, or "" if look() should be called first.
    std::string nameOf(uint32_t uid, uint32_t inode) const;

    uint32_t self() const { return m_self; }

private:
    uint32_t m_self;
    std::unordered_map<uint32_t, std::string> m_bySocket;
    mutable std::unordered_map<uint32_t, std::string> m_accounts;
};

}   // namespace sky
