#include "Machine.h"

#include <cstdio>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <string>
#include <unistd.h>

namespace sky {

namespace {

// The first line of a small file the kernel makes up, without its line end.
std::string lineOf(const std::string &path) {
    char text[1024];
    const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return {};
    const ssize_t got = ::read(fd, text, sizeof text - 1);
    ::close(fd);
    if (got <= 0)
        return {};
    text[got] = 0;
    text[std::strcspn(text, "\n")] = 0;
    return text;
}

}   // namespace

double processorTime(pid_t pid) {
    if (pid <= 0)
        return -1;
    char path[40], text[1024];
    std::snprintf(path, sizeof path, "/proc/%ld/stat", long(pid));
    const int fd = ::open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return -1;
    const ssize_t got = ::read(fd, text, sizeof text - 1);
    ::close(fd);
    if (got <= 0)
        return -1;
    text[got] = 0;
    // The program's name stands in brackets and may hold anything, brackets
    // and spaces too. What follows the last bracket is numbers: the state,
    // ten more, then the time spent in the program and in the kernel for it.
    const char *field = std::strrchr(text, ')');
    if (!field)
        return -1;
    for (int skipped = 0; skipped < 12; ++skipped) {
        field = std::strchr(field + 1, ' ');
        if (!field)
            return -1;
    }
    unsigned long long user = 0, kernel = 0;
    if (std::sscanf(field, " %llu %llu", &user, &kernel) != 2)
        return -1;
    static const long ticks = ::sysconf(_SC_CLK_TCK);
    return double(user + kernel) / double(ticks > 0 ? ticks : 100);
}

bool onBattery(const char *supplies) {
    DIR *folder = ::opendir(supplies);
    if (!folder)
        return false;
    bool draining = false;
    while (const dirent *entry = ::readdir(folder)) {
        if (entry->d_name[0] == '.')
            continue;
        const std::string supply = std::string(supplies) + "/" + entry->d_name;
        if (lineOf(supply + "/type") != "Battery")
            continue;
        // "Device": it powers something plugged into the machine, not the machine.
        if (lineOf(supply + "/scope") == "Device")
            continue;
        if (lineOf(supply + "/status") == "Discharging") {
            draining = true;
            break;
        }
    }
    ::closedir(folder);
    return draining;
}

}   // namespace sky
