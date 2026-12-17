#include "Owners.h"

#include <cctype>
#include <climits>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <pwd.h>
#include <sys/stat.h>
#include <unistd.h>

namespace sky {

namespace {

// The program a process runs: the file's name, without a version tail such
// as python3.13's. Falls back to the name the process gives itself.
std::string programOf(int process) {
    char link[PATH_MAX];
    const ssize_t length = ::readlinkat(process, "exe", link, sizeof link - 1);
    std::string name;
    if (length > 0) {
        link[length] = '\0';
        const char *base = std::strrchr(link, '/');
        name = base ? base + 1 : link;
        // "firefox (deleted)" after an update replaced the file.
        const size_t gone = name.find(" (deleted)");
        if (gone != std::string::npos)
            name.erase(gone);
    }
    if (name.empty()) {
        const int fd = ::openat(process, "comm", O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            char comm[64];
            const ssize_t got = ::read(fd, comm, sizeof comm - 1);
            ::close(fd);
            if (got > 0) {
                comm[got] = '\0';
                name = comm;
                while (!name.empty() && (name.back() == '\n' || name.back() == ' '))
                    name.pop_back();
            }
        }
    }
    // A name is drawn on the desktop: nothing in it may be anything but text.
    std::string clean;
    for (unsigned char c : name)
        if (clean.size() < 24 && (std::isalnum(c) || c == '-' || c == '_' || c == '.' || c == '+'))
            clean.push_back(char(c));
    return clean;
}

}   // namespace

Owners::Owners() : m_self(uint32_t(::getuid())) {}

void Owners::look() {
    m_bySocket.clear();
    DIR *proc = ::opendir("/proc");
    if (!proc)
        return;
    while (const dirent *entry = ::readdir(proc)) {
        if (!std::isdigit(static_cast<unsigned char>(entry->d_name[0])))
            continue;
        const int process = ::openat(::dirfd(proc), entry->d_name, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (process < 0)
            continue;
        struct stat who;
        if (::fstat(process, &who) != 0 || who.st_uid != m_self) {
            ::close(process);
            continue;
        }
        const int fds = ::openat(process, "fd", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (fds < 0) {
            ::close(process);
            continue;
        }
        std::string program;
        DIR *open = ::fdopendir(fds);
        while (const dirent *fd = open ? ::readdir(open) : nullptr) {
            char target[64];
            const ssize_t length = ::readlinkat(fds, fd->d_name, target, sizeof target - 1);
            if (length <= 9)
                continue;
            target[length] = '\0';
            if (std::strncmp(target, "socket:[", 8) != 0)
                continue;
            if (program.empty())
                program = programOf(process);
            if (!program.empty())
                m_bySocket.emplace(uint32_t(std::strtoul(target + 8, nullptr, 10)), program);
        }
        if (open)
            ::closedir(open);
        else
            ::close(fds);
        ::close(process);
    }
    ::closedir(proc);
}

std::string Owners::nameOf(uint32_t uid, uint32_t inode) const {
    if (uid == m_self) {
        const auto found = m_bySocket.find(inode);
        return found == m_bySocket.end() ? std::string() : found->second;
    }
    auto known = m_accounts.find(uid);
    if (known == m_accounts.end()) {
        std::string name;
        if (const passwd *account = ::getpwuid(uid))
            name = account->pw_name;
        if (name.empty())
            name = "uid " + std::to_string(uid);
        known = m_accounts.emplace(uid, name).first;
    }
    return known->second;
}

}   // namespace sky
