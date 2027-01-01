// shadowos-wipe: leaves nothing of a live session in the computer's memory.
//
//   shadowos-wipe --watch    waits, from the start of the session to its end (the service)
//   shadowos-wipe <verb>     poweroff, reboot or halt: how systemd-shutdown calls it, as the
//                            last thing before the machine stops
//
// A live system runs from the stick and writes nothing to it: what the session changed is
// in memory. Two things end a session, and both come down to the same steps here:
//
//   - The stick is pulled out. From then on no program can be read any more, so nothing
//     that is not in memory already can help. This program is one file without libraries,
//     and is locked in memory from its start.
//   - The machine is shut down or restarted. systemd stops everything and spares this
//     program (SurviveFinalKillSignal=), and then calls it by the verb.
//
// The kernel overwrites memory with zeros as soon as it is given back (init_on_free=1, on
// every boot entry). So the work is to have all of it given back: end every program, empty
// every file system that is in memory, let go of the swap that is in memory, close encrypted
// disks so that their keys are dropped, and drop what is cached. Then the power goes.
//
// zswap has to be off (/etc/tmpfiles.d/shadowos-zswap.conf): it unpacks swapped pages in
// a buffer that it keeps, and nothing outside of the kernel can empty that.
//
// File systems on disks are never emptied, only unmounted: see is_in_memory().
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/dm-ioctl.h>
#include <linux/netlink.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/sendfile.h>
#include <sys/signalfd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/swap.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <sys/un.h>
#include <sys/vfs.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

namespace {

constexpr const char* kMedium = "/run/archiso/bootmnt";     // where the stick is mounted
constexpr const char* kSession = "/run/archiso/cowspace";   // what the session changed
constexpr const char* kPidFile = "/run/shadowos-wipe.pid";
constexpr int kPatience = 45;       // seconds after which the power goes, whatever hangs

// Opened at the start: afterwards there may be nothing left to open them from.
int g_log = -1, g_caches = -1, g_session = -1, g_mapper = -1, g_init = -1;

// The stick as the kernel names it: /devices/.../block/sdb, and the partition below it.
char g_disks[8][PATH_MAX];
int g_disk_count = 0;

char g_table[1 << 20];              // the list of mounts

void say(const char* text) {
    char line[256];
    const int n = snprintf(line, sizeof line, "<5>shadowos-wipe: %s\n", text);
    if (g_log >= 0 && write(g_log, line, static_cast<size_t>(n)) < 0) { /* nobody to tell */ }
}

double now() {
    timespec t{};
    clock_gettime(CLOCK_MONOTONIC, &t);
    return static_cast<double>(t.tv_sec) + static_cast<double>(t.tv_nsec) / 1e9;
}

void nap(int ms) {
    const timespec t{ms / 1000, (ms % 1000) * 1000000L};
    nanosleep(&t, nullptr);
}

bool put(const char* path, const char* text) {
    const int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return false;
    const bool ok = write(fd, text, strlen(text)) >= 0;
    close(fd);
    return ok;
}

ssize_t get(const char* path, char* buffer, size_t size) {
    const int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    size_t have = 0;
    ssize_t n;
    while (have + 1 < size && (n = read(fd, buffer + have, size - 1 - have)) > 0) have += static_cast<size_t>(n);
    close(fd);
    buffer[have] = '\0';
    return static_cast<ssize_t>(have);
}

// ── What is mounted ─────────────────────────────────────────────────────────
struct Mount {
    char* device;       // major:minor
    char* path;
    char* type;
    char* source;
};

// A blank in a name is written \040 in the list.
void unescape(char* s) {
    char* to = s;
    for (; *s != '\0'; ++s, ++to) {
        if (s[0] == '\\' && s[1] >= '0' && s[1] <= '3' && s[2] >= '0' && s[2] <= '7' && s[3] >= '0' && s[3] <= '7') {
            *to = static_cast<char>((s[1] - '0') * 64 + (s[2] - '0') * 8 + (s[3] - '0'));
            s += 3;
        } else {
            *to = *s;
        }
    }
    *to = '\0';
}

// Calls what for each mount, the last one first, as they have to be undone.
template <typename What>
void each_mount(What what) {
    ssize_t end = get("/proc/1/mountinfo", g_table, sizeof g_table);
    while (end > 0) {
        if (g_table[end - 1] == '\n') g_table[--end] = '\0';
        char* line = static_cast<char*>(memrchr(g_table, '\n', static_cast<size_t>(end)));
        line = line != nullptr ? line + 1 : g_table;
        end = line - g_table;
        // 36 35 98:0 /root /path options [optional ...] - type source options
        char* save = nullptr;
        Mount m{};
        char* field = strtok_r(line, " ", &save);
        for (int i = 0; field != nullptr && strcmp(field, "-") != 0; ++i, field = strtok_r(nullptr, " ", &save)) {
            if (i == 2) m.device = field;
            if (i == 4) m.path = field;
        }
        m.type = strtok_r(nullptr, " ", &save);
        m.source = strtok_r(nullptr, " ", &save);
        if (field == nullptr || m.path == nullptr || m.type == nullptr || m.source == nullptr) continue;
        unescape(m.path);
        what(m);
    }
}

// ── The stick ───────────────────────────────────────────────────────────────
// Follows a block device down to the disks it is on: a partition to its disk, and what a
// boot stick with several systems on it puts in between (device mapper, loop).
void add_disk(dev_t device, int depth = 0) {
    char link[64], path[PATH_MAX], name[PATH_MAX + 256], text[PATH_MAX];
    snprintf(link, sizeof link, "/sys/dev/block/%u:%u", major(device), minor(device));
    if (depth > 6 || realpath(link, path) == nullptr) return;

    snprintf(name, sizeof name, "%s/loop/backing_file", path);
    if (get(name, text, sizeof text) > 0) {
        text[strcspn(text, "\n")] = '\0';
        struct stat s{};
        if (stat(text, &s) == 0) add_disk(s.st_dev, depth + 1);
        return;
    }
    if (strstr(path, "/devices/virtual/") != nullptr) {
        snprintf(name, sizeof name, "%s/slaves", path);
        DIR* below = opendir(name);
        if (below == nullptr) return;
        while (const dirent* e = readdir(below)) {
            unsigned int major_number = 0, minor_number = 0;
            snprintf(name, sizeof name, "%.4000s/slaves/%.200s/dev", path, e->d_name);
            if (e->d_name[0] != '.' && get(name, text, sizeof text) > 0
                && sscanf(text, "%u:%u", &major_number, &minor_number) == 2)
                add_disk(makedev(major_number, minor_number), depth + 1);
        }
        closedir(below);
        return;
    }
    if (g_disk_count < 8) {
        snprintf(g_disks[g_disk_count], sizeof g_disks[0], "%s", path + strlen("/sys"));
        ++g_disk_count;
    }
}

void find_medium() {
    dev_t device = 0;
    each_mount([&](const Mount& m) {
        unsigned int major_number = 0, minor_number = 0;
        if (strcmp(m.path, kMedium) == 0 && sscanf(m.device, "%u:%u", &major_number, &minor_number) == 2)
            device = makedev(major_number, minor_number);
    });
    if (device != 0) add_disk(device);
}

bool medium_is_there() {
    for (int i = 0; i < g_disk_count; ++i) {
        char path[PATH_MAX + 8];
        snprintf(path, sizeof path, "/sys%.4095s", g_disks[i]);
        if (access(path, F_OK) != 0) return false;
    }
    return true;
}

// Is what was removed the stick, or what the stick is plugged into?
bool holds_medium(const char* gone) {
    const size_t n = strlen(gone);
    for (int i = 0; i < g_disk_count; ++i)
        if (n > 0 && strncmp(g_disks[i], gone, n) == 0 && (g_disks[i][n] == '\0' || g_disks[i][n] == '/')) return true;
    return false;
}

// ── Emptying what is in memory ──────────────────────────────────────────────
// The one question that decides whether files are deleted, asked of every directory
// before anything in it is touched.
bool is_in_memory(int directory) {
    struct statfs s{};
    if (fstatfs(directory, &s) != 0) return false;
    return s.f_type == 0x01021994 /* tmpfs */ || s.f_type == static_cast<__fsword_t>(0x858458f6) /* ramfs */;
}

// Takes the descriptor. Other file systems mounted in here are left alone: their device is
// another one. A file is cut to nothing before it goes, because what still has it open, the
// overlay the system runs on for one, would keep its content.
void empty(int directory, int depth = 0) {
    struct stat here{};
    if (depth > 200 || !is_in_memory(directory) || fstat(directory, &here) != 0) {
        close(directory);
        return;
    }
    DIR* list = fdopendir(directory);
    if (list == nullptr) {
        close(directory);
        return;
    }
    for (int pass = 0; pass < 3; ++pass) {
        bool more = false;
        rewinddir(list);
        while (const dirent* e = readdir(list)) {
            if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
            struct stat s{};
            if (fstatat(directory, e->d_name, &s, AT_SYMLINK_NOFOLLOW) != 0 || s.st_dev != here.st_dev) continue;
            if (S_ISDIR(s.st_mode)) {
                const int below = openat(directory, e->d_name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
                if (below >= 0) empty(below, depth + 1);
                if (unlinkat(directory, e->d_name, AT_REMOVEDIR) == 0) more = true;
                continue;
            }
            if (S_ISREG(s.st_mode)) {
                const int file = openat(directory, e->d_name, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
                if (file >= 0) {
                    if (ftruncate(file, 0) != 0) { /* sealed or in use as swap: unlinking is what is left */ }
                    close(file);
                }
            }
            if (unlinkat(directory, e->d_name, 0) == 0) more = true;
        }
        if (!more) break;
    }
    closedir(list);
}

void empty_memory_file_systems() {
    if (g_session >= 0) {
        const int top = openat(g_session, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (top >= 0) empty(top);
    }
    each_mount([](const Mount& m) {
        if (strcmp(m.type, "tmpfs") != 0 && strcmp(m.type, "ramfs") != 0) return;
        const int top = open(m.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (top >= 0) empty(top);
    });
}

// ── Ending everything ───────────────────────────────────────────────────────
// Who is not ended: the one that guards the time, and at a shutdown the one that called and
// those it was started by. systemd waits for them, and goes on to cut the power without them.
pid_t g_spared[16];
int g_spared_count = 0;

bool is_spared(pid_t pid) {
    for (int i = 0; i < g_spared_count; ++i)
        if (g_spared[i] == pid) return true;
    return false;
}

void spare(pid_t pid) {
    if (pid > 1 && g_spared_count < 16) g_spared[g_spared_count++] = pid;
}

void spare_with_parents(pid_t pid) {
    char path[64], text[1024];
    while (pid > 1 && g_spared_count < 14) {
        spare(pid);
        snprintf(path, sizeof path, "/proc/%d/stat", pid);
        const char* rest = get(path, text, sizeof text) > 0 ? strrchr(text, ')') : nullptr;
        if (rest == nullptr || sscanf(rest + 1, " %*c %d", &pid) != 1) return;
    }
}

struct Programs {
    int running = 0;        // were told to end just now
    int uncollected = 0;    // of those there when the wipe began: whose end nobody took note of yet
};

// Ends every program but the first one, this one and the spared. What was started after
// `began`, on the clock of /proc/<pid>/stat, holds nothing of the session.
Programs end_programs(unsigned long long began = 0) {
    Programs found;
    DIR* all = opendir("/proc");
    if (all == nullptr) return found;
    const pid_t self = getpid();
    while (const dirent* e = readdir(all)) {
        const pid_t pid = static_cast<pid_t>(atoi(e->d_name));
        if (pid <= 1 || pid == self || is_spared(pid)) continue;
        char path[64], text[1024];
        snprintf(path, sizeof path, "/proc/%d/stat", pid);
        if (get(path, text, sizeof text) <= 0) continue;
        const char* rest = strrchr(text, ')');
        char state = 0;
        unsigned long flags = 0;
        unsigned long long start = 0;
        if (rest == nullptr || sscanf(rest + 1, " %c %*d %*d %*d %*d %*d %lu %*u %*u %*u %*u %*u %*u %*d %*d %*d %*d %*d %*d %llu",
                                      &state, &flags, &start) != 3) continue;
        if ((flags & 0x00200000UL) != 0) continue;      // the kernel's own
        if (start <= began) ++found.uncollected;
        if (state == 'Z' || state == 'X') continue;     // has ended
        kill(pid, SIGKILL);
        ++found.running;
    }
    closedir(all);
    return found;
}

// Disks somebody opened during the session. What was still to be written is written while
// they are unmounted. An encrypted one is then closed, and the kernel forgets its key.
void let_go_of_disks() {
    each_mount([](const Mount& m) {
        if (strncmp(m.source, "/dev/", 5) != 0 || strncmp(m.path, "/run/archiso", 12) == 0 || strcmp(m.path, "/") == 0) return;
        umount2(m.path, MNT_DETACH);
    });
    if (g_mapper >= 0) {
        dm_ioctl all{};
        all.version[0] = DM_VERSION_MAJOR;
        all.data_size = sizeof all;
        all.flags = DM_DEFERRED_REMOVE;
        ioctl(g_mapper, DM_REMOVE_ALL, &all);
    }
}

void let_go_of_swap() {
    char table[4096];
    if (get("/proc/swaps", table, sizeof table) > 0) {
        char* save = nullptr;
        strtok_r(table, "\n", &save);               // the headings
        while (char* line = strtok_r(nullptr, "\n", &save)) {
            line[strcspn(line, " \t")] = '\0';
            swapoff(line);
        }
    }
    // Swap in memory is packed and unpacked in buffers that outlive it: they still have the
    // last pages in them, until the device is reset. At a shutdown systemd has switched the
    // swap off by now, which does not do that.
    DIR* all = opendir("/sys/block");
    if (all == nullptr) return;
    while (const dirent* e = readdir(all)) {
        if (strncmp(e->d_name, "zram", 4) != 0) continue;
        char reset[128];
        snprintf(reset, sizeof reset, "/sys/block/%.64s/reset", e->d_name);
        // It refuses for as long as somebody has the device open.
        for (int tries = 0; !put(reset, "1") && tries < 50; ++tries) nap(10);
    }
    closedir(all);
}

void drop_caches() {
    if (g_caches >= 0 && pwrite(g_caches, "3", 1, 0) < 0) { /* no more can be done */ }
}

// Waits for a child, so long and no longer.
void wait_for(pid_t child, double seconds) {
    const double until = now() + seconds;
    while (child > 0 && now() < until && waitpid(child, nullptr, WNOHANG) == 0) nap(20);
}

// caller: who asked for it, at a shutdown; 0 when the stick is gone.
[[noreturn]] void wipe(int how, pid_t caller) {
    const double started = now();
    timespec boot{};
    clock_gettime(CLOCK_BOOTTIME, &boot);
    const unsigned long long began = static_cast<unsigned long long>(boot.tv_sec) * 100 + static_cast<unsigned long long>(boot.tv_nsec / 10000000);
    // systemd may want to stop this service too, now that the stick is gone.
    sigset_t every;
    sigfillset(&every);
    sigprocmask(SIG_BLOCK, &every, nullptr);
    if (caller == 0) kill(-1, SIGKILL);             // all of them at once
    else spare_with_parents(caller);
    // Whatever hangs from here on, a dying disk for one, the power goes.
    const pid_t guard = fork();
    if (guard == 0) {
        nap(kPatience * 1000);
        reboot(how);
        _exit(1);
    }
    spare(guard);
    if (caller == 0) {
        // What a program had in the processor's registers, a key or a line of text, the
        // kernel keeps until somebody has taken note of the program's end. That falls to the
        // first program, when the parent has ended too. It gets time for it while it is getting
        // on with it, and then stands still, so that it starts nothing again of what is ended.
        int left = end_programs(began).uncollected;
        for (double last = now(); left > 0 && now() - last < 1.5 && now() - started < 10;) {
            nap(10);
            const int still = end_programs(began).uncollected;
            if (still < left) last = now();
            left = still;
        }
        if (g_init >= 0 && write(g_init, "1", 1) < 0) { /* then it is ended again below */ }
    }
    empty_memory_file_systems();
    const double ending = now();
    while (end_programs().running > 0 && now() - ending < 4) nap(20);
    empty_memory_file_systems();                    // what they wrote with their last breath
    const pid_t disks = fork();
    if (disks == 0) {
        let_go_of_disks();
        _exit(0);
    }
    wait_for(disks, 6);
    let_go_of_swap();
    drop_caches();
    drop_caches();                                  // what only the first round let go of
    char text[96];
    snprintf(text, sizeof text, "memory is wiped, %.1f seconds", now() - started);
    say(text);
    reboot(how);
    for (;;) pause();
}

// ── The two ways in ─────────────────────────────────────────────────────────
void tell_systemd(const char* state) {
    const char* path = getenv("NOTIFY_SOCKET");
    if (path == nullptr) return;
    sockaddr_un to{};
    to.sun_family = AF_UNIX;
    const size_t n = strlen(path);
    if (n < 2 || n >= sizeof to.sun_path) return;
    memcpy(to.sun_path, path, n);
    if (path[0] == '@') to.sun_path[0] = '\0';
    const int fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return;
    sendto(fd, state, strlen(state), 0, reinterpret_cast<sockaddr*>(&to), static_cast<socklen_t>(offsetof(sockaddr_un, sun_path) + n));
    close(fd);
}

int fail(const char* what) {
    fprintf(stderr, "shadowos-wipe: %s: %s\n", what, strerror(errno));
    return 1;
}

int watch() {
    g_log = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    g_caches = open("/proc/sys/vm/drop_caches", O_WRONLY | O_CLOEXEC);
    g_mapper = open("/dev/mapper/control", O_RDWR | O_CLOEXEC);
    // Not if this program is in there with it: it would stop itself.
    char group[256];
    if (get("/proc/self/cgroup", group, sizeof group) > 0 && strstr(group, "/init.scope") == nullptr)
        g_init = open("/sys/fs/cgroup/init.scope/cgroup.freeze", O_WRONLY | O_CLOEXEC);
    // A view of its own: systemd unmounts the other one while it shuts down, and the
    // overlay goes on holding what is in it.
    g_session = static_cast<int>(syscall(SYS_open_tree, AT_FDCWD, kSession, 1U /* OPEN_TREE_CLONE */ | O_CLOEXEC));
    if (g_session < 0) g_session = open(kSession, O_PATH | O_DIRECTORY | O_CLOEXEC);
    if (g_session < 0) return fail(kSession);

    // Before the stick is looked up, so that it cannot go unnoticed in between.
    const int events = socket(AF_NETLINK, SOCK_DGRAM | SOCK_CLOEXEC, NETLINK_KOBJECT_UEVENT);
    sockaddr_nl kernel{};
    kernel.nl_family = AF_NETLINK;
    kernel.nl_groups = 1;
    if (events < 0 || bind(events, reinterpret_cast<sockaddr*>(&kernel), sizeof kernel) != 0) return fail("the kernel's events");

    sigset_t calls;
    sigemptyset(&calls);
    sigaddset(&calls, SIGUSR1);
    sigprocmask(SIG_BLOCK, &calls, nullptr);
    const int called = signalfd(-1, &calls, SFD_CLOEXEC);
    if (called < 0) return fail("signalfd");

    find_medium();
    if (mlockall(MCL_CURRENT | MCL_FUTURE) != 0) return fail("staying in memory");

    char pid[16];
    snprintf(pid, sizeof pid, "%d\n", getpid());
    const int file = open(kPidFile, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (file < 0 || write(file, pid, strlen(pid)) < 0) return fail(kPidFile);
    close(file);

    if (!medium_is_there()) {
        say("the stick is gone");
        wipe(RB_POWER_OFF, 0);
    }
    // A system that was copied to memory as a whole has let go of its stick, and it may go.
    tell_systemd(g_disk_count > 0 ? "READY=1\nSTATUS=Watching the stick ShadowOS runs from."
                                  : "READY=1\nSTATUS=ShadowOS does not run from a stick; memory is wiped at shutdown.");

    pollfd both[2] = {{events, POLLIN, 0}, {called, POLLIN, 0}};
    for (;;) {
        if (poll(both, 2, -1) < 0) continue;
        if ((both[1].revents & POLLIN) != 0) {
            signalfd_siginfo call{};
            if (read(called, &call, sizeof call) == static_cast<ssize_t>(sizeof call) && call.ssi_uid == 0) {
                say("shutting down");
                wipe(call.ssi_int, static_cast<pid_t>(call.ssi_pid));
            }
        }
        if (both[0].revents == 0) continue;
        char event[8192];
        sockaddr_nl from{};
        socklen_t size = sizeof from;
        const ssize_t n = recvfrom(events, event, sizeof event - 1, MSG_DONTWAIT, reinterpret_cast<sockaddr*>(&from), &size);
        bool gone = false;
        if (n > 0 && from.nl_pid == 0) {            // 0: from the kernel, and nobody else
            event[n] = '\0';
            gone = strncmp(event, "remove@", 7) == 0 && holds_medium(event + 7);
        } else if (n < 0 && errno == ENOBUFS) {     // so many events at once that some were lost
            gone = !medium_is_there();
        }
        if (gone) {
            say("the stick was pulled out");
            wipe(RB_POWER_OFF, 0);
        }
    }
}

// Starts itself again from a copy that is in no file system. The program can be one of the
// files of the session, after an update of its package for one, and those are emptied: it
// would cut away the ground it stands on.
void move_to_memory(char** argv) {
    char exe[PATH_MAX];
    const ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1);
    if (n <= 0) return;
    exe[n] = '\0';
    if (strncmp(exe, "/memfd:", 7) == 0) return;    // it is there
    const int from = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
    const int to = static_cast<int>(syscall(SYS_memfd_create, "shadowos-wipe", 1U /* MFD_CLOEXEC */ | 0x10U /* MFD_EXEC */));
    struct stat s{};
    if (from >= 0 && to >= 0 && fstat(from, &s) == 0) {
        off_t have = 0;
        while (have < s.st_size && sendfile(to, from, &have, static_cast<size_t>(s.st_size - have)) > 0) {}
        if (have == s.st_size) fexecve(to, argv, environ);
    }
    // Without it, it still does all of its work wherever its file is the image's own.
    fprintf(stderr, "shadowos-wipe: cannot run from memory: %s\n", strerror(errno));
    if (from >= 0) close(from);
    if (to >= 0) close(to);
}

int call(const char* verb) {
    int how;
    if (strcmp(verb, "poweroff") == 0) how = RB_POWER_OFF;
    else if (strcmp(verb, "reboot") == 0) how = RB_AUTOBOOT;
    else if (strcmp(verb, "halt") == 0) how = RB_HALT_SYSTEM;
    else return 0;
    char text[32];
    if (get(kPidFile, text, sizeof text) <= 0) return 0;        // an installed system: nobody watches
    const pid_t pid = static_cast<pid_t>(atoi(text));
    char path[64], other[PATH_MAX], self[PATH_MAX];
    snprintf(path, sizeof path, "/proc/%d/exe", pid);
    const ssize_t a = readlink(path, other, sizeof other), b = readlink("/proc/self/exe", self, sizeof self);
    if (pid <= 1 || a <= 0 || a != b || memcmp(other, self, static_cast<size_t>(a)) != 0) return 0;
    sigval value{};
    value.sival_int = how;
    if (sigqueue(pid, SIGUSR1, value) != 0) return 0;
    nap((kPatience + 5) * 1000);                    // the machine is off long before
    return 1;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: shadowos-wipe --watch | poweroff | reboot | halt\n");
        return 2;
    }
    if (getuid() != 0) {
        fprintf(stderr, "shadowos-wipe: only root can do this\n");
        return 1;
    }
    move_to_memory(argv);
    return strcmp(argv[1], "--watch") == 0 ? watch() : call(argv[1]);
}
