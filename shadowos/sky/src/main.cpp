// shadowos-sky: the desktop background that shows what this machine is
// connected to.
//
// Once a second it asks the kernel which connections there are and what each
// has carried, and draws that. Nothing else is known to it and nothing is
// made up. It is meant to cost nothing that anybody would notice:
//
//   - the picture is drawn again only when the answer has changed;
//   - frames are sent only while something flows, thirty a second at most,
//     and each touches only the few pixels that moved;
//   - the compositor is told only which pixels changed, for the picture as
//     for the frames;
//   - where the background is covered or the screen is off, nothing is drawn;
//   - on battery, or when started with --calm, nothing moves at all and the
//     picture is drawn again every few seconds at the most;
//   - where the compositor has to work hard for the frames (it composes in
//     software, or is busy with something else), they stop for a while;
//   - in gaming mode it does not even ask.
#include "Machine.h"
#include "Owners.h"
#include "Picture.h"
#include "Screen.h"
#include "Sky.h"
#include "Sockets.h"
#include "Thrift.h"

#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QFileSystemWatcher>
#include <QGuiApplication>
#include <QSocketNotifier>
#include <QTimer>
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <map>
#include <memory>
#include <optional>
#include <pwd.h>
#include <sys/random.h>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>
#include <unordered_set>

using namespace sky;

namespace {

constexpr int LookEvery = 1000;             // milliseconds between two looks
constexpr int QuietLookEvery = 3000;        // when nothing has changed or been carried for a while
constexpr int QuietAfter = 20;              // looks without news before the looks grow rarer
constexpr int RestingLookEvery = 5000;      // in gaming mode: only whether it still is gaming mode
constexpr int BeatEvery = 33;               // milliseconds between two frames while something moves
constexpr double BeatAtMost = 0.25;         // seconds the beads move on in one frame, however late it is
constexpr qint64 StillShare = 50;          // the still part is drawn for a fiftieth of the time at the most
constexpr qint64 CalmStillEvery = 3'000'000'000;   // nanoseconds between two pictures when calm
constexpr double PowerEvery = 10;           // seconds between two looks at what the machine runs on

const char ModeFile[] = "/var/lib/shadowos/current-mode";

// What it ends with, for whoever started it.
constexpr int Fine = 0;
constexpr int Misused = 2;
constexpr int NoDesk = 3;       // no compositor that takes a background: show a still picture
constexpr int NoSockets = 4;    // the kernel will not say what is connected: show a still picture

struct Options {
    std::optional<Mode> mode;   // not the one the system is in
    bool names = true;
    bool calm = false;          // no beads, and the picture drawn again less often
    bool status = false;
    QString snapshot;
    QSize size{1920, 1080};
    qreal scale = 1;
    int wait = 2;
};

void usage(FILE *to) {
    std::fputs(
        "shadowos-sky: the desktop background that shows what this machine is connected to\n"
        "\n"
        "  shadowos-sky                  be the background of this Wayland session\n"
        "  shadowos-sky --status         say what it sees, and stop\n"
        "  shadowos-sky --snapshot FILE  draw one picture of it into a PNG file, and stop\n"
        "\n"
        "  --calm            nothing moves, and the picture changes every few seconds at the most\n"
        "  --no-names        do not write the names of programs into the picture\n"
        "  --mode NAME       draw as in this mode instead of the one the system is in\n"
        "  --size WxH        the size of a snapshot (1920x1080)\n"
        "  --scale N         how many pixels to one unit of a snapshot (1)\n"
        "  --wait SECONDS    how long to watch before a snapshot or a status (2)\n"
        "\n"
        "It reads the kernel's list of connections once a second. It sends nothing, looks\n"
        "no name up, shows no address and keeps nothing on disk but the key that decides\n"
        "where in the sky a place lies.\n",
        to);
}

std::optional<Options> parse(const QStringList &arguments) {
    Options options;
    for (int i = 1; i < arguments.size(); ++i) {
        const QString &argument = arguments[i];
        const auto value = [&]() -> std::optional<QString> {
            if (i + 1 >= arguments.size())
                return std::nullopt;
            return arguments[++i];
        };
        if (argument == "--calm") {
            options.calm = true;
        } else if (argument == "--no-names") {
            options.names = false;
        } else if (argument == "--status") {
            options.status = true;
        } else if (argument == "--snapshot") {
            const auto file = value();
            if (!file || file->isEmpty())
                return std::nullopt;
            options.snapshot = *file;
        } else if (argument == "--mode") {
            const auto name = value();
            if (!name)
                return std::nullopt;
            options.mode = modeNamed(name->toStdString());
        } else if (argument == "--size") {
            const auto size = value();
            const QStringList parts = size ? size->split('x') : QStringList();
            if (parts.size() != 2)
                return std::nullopt;
            options.size = QSize(parts[0].toInt(), parts[1].toInt());
            if (options.size.width() < 320 || options.size.height() < 200
                || options.size.width() > 16384 || options.size.height() > 16384)
                return std::nullopt;
        } else if (argument == "--scale") {
            const auto scale = value();
            options.scale = scale ? scale->toDouble() : 0;
            if (options.scale < 0.5 || options.scale > 4)
                return std::nullopt;
        } else if (argument == "--wait") {
            const auto wait = value();
            bool whole = false;
            options.wait = wait ? wait->toInt(&whole) : -1;
            if (!whole || options.wait < 0 || options.wait > 3600)
                return std::nullopt;
        } else {
            return std::nullopt;
        }
    }
    return options;
}

// The key that scatters the places over the sky. It is this machine's and
// this user's own, so the same places lie elsewhere in anybody else's sky.
// It is kept so that the sky looks the same tomorrow; where it cannot be
// kept, it lasts until the program ends.
std::optional<std::array<uint8_t, 16>> machineKey() {
    std::array<uint8_t, 16> key{};
    QString folder = qEnvironmentVariable("XDG_STATE_HOME");
    if (folder.isEmpty())
        folder = QDir::homePath() + "/.local/state";
    folder += "/shadowos";
    const QByteArray path = QFile::encodeName(folder + "/sky.key");

    int fd = ::open(path.constData(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd >= 0) {
        const ssize_t got = ::read(fd, key.data(), key.size());
        ::close(fd);
        if (got == ssize_t(key.size()))
            return key;
    }
    if (::getrandom(key.data(), key.size(), 0) != ssize_t(key.size()))
        return std::nullopt;

    if (QDir().mkpath(folder)) {
        ::chmod(QFile::encodeName(folder).constData(), 0700);
        const QByteArray fresh = path + ".new";
        ::unlink(fresh.constData());
        fd = ::open(fresh.constData(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (fd >= 0) {
            const bool written = ::write(fd, key.data(), key.size()) == ssize_t(key.size());
            ::close(fd);
            if (!written || ::rename(fresh.constData(), path.constData()) != 0)
                ::unlink(fresh.constData());
        }
    }
    return key;
}

// The mode the system is in. Nothing when the file is being written this moment.
std::optional<Mode> modeOnFile() {
    QFile file(QString::fromLatin1(ModeFile));
    if (!file.open(QIODevice::ReadOnly))
        return Mode::Normal;
    const QByteArray name = file.read(64).trimmed();
    if (name.isEmpty())
        return std::nullopt;
    return modeNamed(name.toStdString());
}

const char *nameOf(Mode mode) {
    switch (mode) {
    case Mode::Privacy: return "privacy";
    case Mode::Ghost:   return "ghost";
    case Mode::Dev:     return "dev";
    case Mode::Gaming:  return "gaming";
    case Mode::Pentest: return "pentest";
    case Mode::Normal:  break;
    }
    return "normal";
}

// ── What is connected ───────────────────────────────────────────────────────

class Watch {
public:
    Watch(const std::array<uint8_t, 16> &key, uint32_t torUid, const Options &options)
        : m_sky(key, torUid), m_options(options) {
        m_clock.start();
    }

    bool open(std::string *why) { return m_table.open(why); }
    bool hearsEndings() const { return m_table.endedFd() >= 0; }
    int endedFd() const { return m_table.endedFd(); }

    // Ask the kernel again. False when it gave no answer.
    bool look(std::string *why) {
        Mode mode = m_sky.mode();
        if (m_options.mode)
            mode = *m_options.mode;
        else if (const auto onFile = modeOnFile())
            mode = *onFile;

        // Gaming mode is for the game: no questions, no picture of the network.
        if (mode == Mode::Gaming) {
            if (!m_resting) {
                m_resting = true;
                m_sky.rest(mode);
                m_nameless.clear();
            }
            std::vector<Socket> unread;
            m_table.readEnded(&unread);
            return true;
        }
        m_resting = false;

        std::vector<Socket> sockets, ended;
        std::vector<uint16_t> listening;
        if (!m_table.read(&sockets, &listening, why))
            return false;
        m_table.readEnded(&ended);

        if (m_options.names) {
            // The user's processes are only looked through when one of their
            // sockets has no name yet, and not again for one that never gets one.
            std::unordered_set<uint32_t> nameless;
            bool news = false;
            const auto unnamed = [&](const Socket &s) {
                if (s.uid != m_owners.self() || s.inode == 0)
                    return false;
                const Reach reach = reachOf(s.remote);
                return (reach == Reach::Far || reach == Reach::Near) && m_owners.nameOf(s.uid, s.inode).empty();
            };
            for (const Socket &s : sockets)
                if (unnamed(s) && !m_nameless.count(s.inode))
                    news = true;
            if (news)
                m_owners.look();
            for (const Socket &s : sockets)
                if (unnamed(s))
                    nameless.insert(s.inode);
            m_nameless.swap(nameless);
        }
        const Sky::Namer namer = [this](uint32_t uid, uint32_t inode) {
            return m_options.names ? m_owners.nameOf(uid, inode) : std::string();
        };
        // The clock starts above nothing, which the sky takes for "never looked".
        m_sky.look(1 + m_clock.nsecsElapsed() / 1e9, sockets, listening, ended, namer, mode);
        return true;
    }

    Sky &sky() { return m_sky; }
    bool resting() const { return m_resting; }

private:
    SocketTable m_table;
    Owners m_owners;
    Sky m_sky;
    Options m_options;
    QElapsedTimer m_clock;
    bool m_resting = false;
    std::unordered_set<uint32_t> m_nameless;
};

// ── One picture, and done ───────────────────────────────────────────────────

void watchFor(Watch &watch, int seconds, std::string *why) {
    watch.look(why);
    for (int i = 0; i < seconds; ++i) {
        std::this_thread::sleep_for(std::chrono::seconds(1));
        watch.look(why);
    }
}

int status(Watch &watch, const Options &options) {
    std::string why;
    watchFor(watch, options.wait, &why);
    if (!why.empty()) {
        std::fprintf(stderr, "shadowos-sky: %s\n", why.c_str());
        return NoSockets;
    }
    const Sky &sky = watch.sky();
    int far = 0, near = 0, flowing = 0, reaching = 0;
    for (const auto &[address, host] : sky.hosts())
        ++(host.reach == Reach::Near ? near : far);
    for (const auto &[cookie, link] : sky.links()) {
        flowing += link.level > 0 && !link.datagram;
        reaching += link.reaching;
    }
    std::string programs;
    for (const auto &[name, program] : sky.programs())
        programs += (programs.empty() ? "" : " ") + name;
    std::printf("mode: %s\n", nameOf(sky.mode()));
    std::printf("watching: %s\n", watch.resting() ? "no" : "yes");
    std::printf("connections: %zu\n", sky.links().size());
    std::printf("carrying: %d\n", flowing);
    std::printf("unanswered: %d\n", reaching);
    std::printf("places: %d far, %d near\n", far, near);
    std::printf("programs: %s\n", programs.c_str());
    std::printf("endings: %s\n", watch.hearsEndings() ? "heard" : "not heard");
    return Fine;
}

int snapshot(Watch &watch, const Options &options) {
    std::string why;
    watchFor(watch, options.wait, &why);
    if (!why.empty()) {
        std::fprintf(stderr, "shadowos-sky: %s\n", why.c_str());
        return NoSockets;
    }
    Picture picture;
    picture.resize(options.size, options.scale);
    QImage image;
    picture.still(&image, watch.sky(), options.names);
    // A moment of the beads, as the desktop would show them.
    Motion motion;
    motion.follow(picture.threads());
    for (const Glimpse &glimpse : watch.sky().takeGlimpses())
        motion.glimpse(picture.glimpse(watch.sky(), glimpse), glimpse.answered);
    for (int i = 0; i < 60; ++i)
        motion.advance(BeatEvery / 1000.0, options.scale);
    motion.paint(&image, options.scale);
    if (!image.save(options.snapshot, "PNG")) {
        std::fprintf(stderr, "shadowos-sky: cannot write %s\n", qPrintable(options.snapshot));
        return 1;
    }
    return Fine;
}

// ── The background of the desktop ───────────────────────────────────────────

class Background {
public:
    Background(Watch &watch, const Options &options) : m_watch(watch), m_options(options), m_calm(options.calm) {}

    int run(QGuiApplication &app) {
        std::string why;
        if (!m_watch.look(&why)) {
            std::fprintf(stderr, "shadowos-sky: %s\n", why.c_str());
            return NoSockets;
        }
        m_face = m_watch.sky().face();
        m_clock.start();

        m_desk.onReady = [this](Screen &screen) { ready(screen); };
        m_desk.onGone = [this](Screen &screen) { m_views.erase(&screen); };
        m_desk.onShown = [this](Screen &screen) { shown(screen); };
        if (!m_desk.open(&why)) {
            std::fprintf(stderr, "shadowos-sky: %s\n", why.c_str());
            return NoDesk;
        }
        m_compositor = m_desk.compositor();

        QSocketNotifier compositor(m_desk.fd(), QSocketNotifier::Read);
        QObject::connect(&compositor, &QSocketNotifier::activated, &app, [&] {
            if (!m_desk.read())
                app.quit();     // the session has ended
        });

        m_look.setInterval(LookEvery);
        QObject::connect(&m_look, &QTimer::timeout, &app, [this] { look(); });
        m_look.start();

        // Only listened to while the looks are rare: then an ending is news.
        if (m_watch.endedFd() >= 0) {
            m_endings = std::make_unique<QSocketNotifier>(m_watch.endedFd(), QSocketNotifier::Read);
            m_endings->setEnabled(false);
            QObject::connect(m_endings.get(), &QSocketNotifier::activated, &app, [this] {
                m_endings->setEnabled(false);
                m_soon.start();
            });
        }

        m_gauge.setInterval(int(Thrift::Every * 1000));
        QObject::connect(&m_gauge, &QTimer::timeout, &app, [this] { gauge(); });

        m_beat.setInterval(BeatEvery);
        m_beat.setTimerType(Qt::PreciseTimer);
        QObject::connect(&m_beat, &QTimer::timeout, &app, [this] { beat(); });

        // A change of mode shows at once, not at the next look.
        QFileSystemWatcher modes;
        m_soon.setSingleShot(true);
        m_soon.setInterval(60);
        QObject::connect(&m_soon, &QTimer::timeout, &app, [this] { look(true); });
        const auto watchModes = [&] {
            const QString file = QString::fromLatin1(ModeFile);
            const QString folder = QFileInfo(file).path();
            if (QFileInfo::exists(folder) && !modes.directories().contains(folder))
                modes.addPath(folder);
            if (QFileInfo::exists(file) && !modes.files().contains(file))
                modes.addPath(file);
        };
        if (!m_options.mode) {
            watchModes();
            QObject::connect(&modes, &QFileSystemWatcher::fileChanged, &app, [&] { watchModes(); m_soon.start(); });
            QObject::connect(&modes, &QFileSystemWatcher::directoryChanged, &app, [&] { watchModes(); m_soon.start(); });
        }

        // For whoever wants to check what this costs: a line every half minute.
        QTimer account;
        if (qEnvironmentVariableIsSet("SHADOWOS_SKY_COST")) {
            m_accounts = true;
            account.setInterval(30000);
            QObject::connect(&account, &QTimer::timeout, &app, [this] {
                std::fprintf(stderr, "shadowos-sky: in 30 s: %d looks (%.1f ms), %d pictures (%.1f ms), %d frames (%.1f ms)\n",
                             m_looks.times, m_looks.ns / 1e6, m_pictures.times, m_pictures.ns / 1e6,
                             m_frames.times, m_frames.ns / 1e6);
                m_looks = m_pictures = m_frames = Spent();
            });
            account.start();
        }

        pace();
        return app.exec();
    }

private:
    // How often something was done, and how long it took altogether.
    struct Spent {
        int times = 0;
        qint64 ns = 0;
    };
    struct Timed {
        Timed(const QElapsedTimer &clock, Spent *spent) : clock(clock), spent(spent), began(clock.nsecsElapsed()) {}
        ~Timed() {
            ++spent->times;
            spent->ns += clock.nsecsElapsed() - began;
        }
        const QElapsedTimer &clock;
        Spent *spent;
        qint64 began;
    };

    struct View {
        Picture picture;
        Motion motion;
        Marks marks;            // of the still part as the compositor last had it
        QImage still;
        bool stale = true;      // the still part is older than what is known
        double owed = 0;        // seconds the beads have not been moved on by
        qint64 notBefore = 0;   // when the still part may be drawn again, on m_clock
    };

    // A screen has its size: everything on it is drawn.
    void ready(Screen &screen) {
        auto &view = m_views[&screen];
        if (!view) {
            view = std::make_unique<View>();
            View *seen = view.get();
            screen.setPaint([seen, &screen](QImage &frame, const QRegion &todo) {
                if (seen->still.size() != frame.size())
                    return;
                // The still part back where a bead was, then the beads where they are now.
                for (const QRect &rect : todo)
                    for (int y = rect.top(); y <= rect.bottom(); ++y)
                        std::memcpy(frame.scanLine(y) + rect.left() * 4, seen->still.constScanLine(y) + rect.left() * 4,
                                    size_t(rect.width()) * 4);
                seen->motion.paint(&frame, screen.scale());
            });
        }
        view->picture.resize(screen.size(), screen.scale());
        draw(screen, *view);
        pace();
    }

    // Drawing the still part is the one thing here that takes real work: a
    // few milliseconds for a whole screen. It is done once a second
    // at the most, and never for more than a fiftieth of the time.
    void draw(Screen &screen, View &view) {
        const qint64 began = m_clock.nsecsElapsed();
        view.picture.still(&view.still, m_watch.sky(), m_options.names);
        view.motion.follow(view.picture.threads());
        if (beadsRest())
            view.motion.stop();
        view.stale = false;
        const qint64 took = m_clock.nsecsElapsed() - began;
        view.notBefore = began + took + StillShare * took;
        if (m_calm)
            view.notBefore = std::max(view.notBefore, began + CalmStillEvery);
        ++m_pictures.times;
        m_pictures.ns += took;
        // Only what differs from the picture before, and where a bead was left behind.
        screen.show(changedSince(view.still, &view.marks) + view.motion.left(screen.scale()));
    }

    // `early`: not at its time, but because something happened.
    void look(bool early = false) {
        const Timed timed(m_clock, &m_looks);
        std::string why;
        if (!m_watch.look(&why)) {
            if (!m_complained)
                std::fprintf(stderr, "shadowos-sky: %s\n", why.c_str());
            m_complained = true;
            return;
        }
        m_complained = false;

        Sky &sky = m_watch.sky();
        const uint64_t face = sky.face();
        const bool changed = face != m_face;
        m_face = face;
        const std::vector<Glimpse> glimpses = sky.takeGlimpses();

        // Asking is what costs when nothing is drawn: the kernel walks through
        // its whole table for every answer. A machine that has been quiet for a
        // while is asked less often, until a connection ends or a look finds news.
        bool carrying = false;
        for (const auto &[cookie, link] : sky.links())
            carrying |= link.counted && !link.reaching && (link.up >= 64 || link.down >= 64);
        m_quiet = changed || carrying || !glimpses.empty() ? 0 : m_quiet + 1;
        const bool quiet = m_quiet >= QuietAfter && !m_watch.resting();
        // Nothing to draw for a while: the memory frames are drawn in is given back.
        const bool idle = m_quiet >= QuietAfter || m_watch.resting();
        const int every = m_watch.resting() ? RestingLookEvery : quiet ? QuietLookEvery : LookEvery;
        if (m_look.interval() != every)
            m_look.setInterval(every);
        if (m_endings)
            m_endings->setEnabled(quiet && !early);     // one early look between two regular ones

        // What the machine runs on is looked at now and then: on its battery it
        // has better things to spend it on than beads.
        if (!m_options.calm && seconds() - m_poweredAt >= PowerEvery) {
            m_poweredAt = seconds();
            m_calm = onBattery();
        }
        const bool resting = beadsRest();
        for (const auto &[screen, view] : m_views) {
            view->stale |= changed;
            if (!screen->ready())
                continue;
            const bool hidden = screen->hidden();
            if (view->stale && !hidden && m_clock.nsecsElapsed() >= view->notBefore) {
                draw(*screen, *view);
            } else {
                view->picture.carry(sky);
                view->motion.follow(view->picture.threads());
                if (resting)
                    view->motion.stop();
                screen->show(view->motion.left(screen->scale()));
            }
            for (const Glimpse &glimpse : glimpses)
                if (!hidden && !resting)
                    view->motion.glimpse(view->picture.glimpse(sky, glimpse), glimpse.answered);
            if (idle)
                screen->rest();
        }
        pace();
    }

    void beat() {
        const Timed timed(m_clock, &m_frames);
        const double seconds = m_sinceBeat.nsecsElapsed() / 1e9;
        m_sinceBeat.restart();
        for (const auto &[screen, view] : m_views) {
            if (!screen->ready())
                continue;
            view->owed += seconds;
            // The compositor still has the last frame: the beads wait for it.
            if (screen->busy())
                continue;
            const QRegion touched = view->motion.advance(std::min(view->owed, BeatAtMost), screen->scale());
            view->owed = 0;
            screen->show(touched);
            ++m_sent;
        }
        pace();
    }

    // The background is in sight again, or the compositor has caught up.
    void shown(Screen &screen) {
        const auto found = m_views.find(&screen);
        if (found == m_views.end())
            return;
        if (found->second->stale && m_clock.nsecsElapsed() >= found->second->notBefore)
            draw(screen, *found->second);
        pace();
    }

    // What the frames cost the compositor. It is read every two seconds for as
    // long as frames are sent: on a compositor too slow to keep up the beat
    // stops and starts many times a second, and that is the very case this is for.
    void gauge() {
        const double now = seconds(), spent = processorTime(m_compositor);
        const int sent = m_sent;
        m_sent = 0;
        if (sent == 0) {
            // Nothing has moved since the last reading: nothing to hold against the beads.
            m_gauge.stop();
            return;
        }
        double share = 0;
        if (spent >= 0 && m_gaugedSpent >= 0 && now > m_gaugedAt) {
            share = (spent - m_gaugedSpent) / (now - m_gaugedAt);
            m_thrift.spent(now, share);
        }
        m_gaugedAt = now;
        m_gaugedSpent = spent;
        if (!m_thrift.resting(now))
            return;
        if (m_accounts)
            std::fprintf(stderr, "shadowos-sky: the compositor used %.0f%% of a processor while the beads moved: they rest\n", share * 100);
        for (const auto &[screen, view] : m_views) {
            view->motion.stop();
            if (screen->ready())
                screen->show(view->motion.left(screen->scale()));
        }
        pace();
    }

    double seconds() const { return m_clock.nsecsElapsed() / 1e9; }

    // The beads do not move: it was asked for, the machine is on its battery,
    // or the compositor is paying too much for them.
    bool beadsRest() const { return m_calm || m_thrift.resting(seconds()); }

    // Frames only while something moves where it can be seen, and the
    // compositor is not paying too much for them.
    void pace() {
        bool moving = false;
        for (const auto &[screen, view] : m_views)
            moving |= screen->ready() && !screen->hidden() && view->motion.moving();
        moving &= !beadsRest();
        if (moving && !m_beat.isActive()) {
            m_sinceBeat.start();
            for (const auto &[screen, view] : m_views)
                view->owed = 0;
            m_beat.start();
            if (!m_gauge.isActive()) {
                m_thrift.begin();
                m_sent = 0;
                m_gaugedAt = seconds();
                m_gaugedSpent = processorTime(m_compositor);
                m_gauge.start();
            }
        } else if (!moving && m_beat.isActive()) {
            m_beat.stop();
        }
    }

    Watch &m_watch;
    Options m_options;
    Desk m_desk;
    std::map<Screen *, std::unique_ptr<View>> m_views;
    QTimer m_look, m_beat, m_soon, m_gauge;
    QElapsedTimer m_sinceBeat, m_clock;
    uint64_t m_face = 0;
    bool m_complained = false;
    int m_quiet = 0;            // looks in a row that found nothing new
    Thrift m_thrift;
    bool m_calm = false;        // asked for, or on battery
    double m_poweredAt = -1e9;  // when what the machine runs on was last looked at, on m_clock
    pid_t m_compositor = 0;
    double m_gaugedAt = 0;      // when the compositor's processor time was last read, on m_clock
    double m_gaugedSpent = -1;  // and what it was
    int m_sent = 0;             // frames since then
    bool m_accounts = false;    // SHADOWOS_SKY_COST: say what this costs
    Spent m_looks, m_pictures, m_frames;
    std::unique_ptr<QSocketNotifier> m_endings;
};

}   // namespace

int main(int argc, char **argv) {
    for (int i = 1; i < argc; ++i) {
        if (!std::strcmp(argv[i], "--help") || !std::strcmp(argv[i], "-h")) {
            usage(stdout);
            return Fine;
        }
        if (!std::strcmp(argv[i], "--version")) {
            std::puts("shadowos-sky " SKY_VERSION);
            return Fine;
        }
    }

    // Qt is here for its painter and its fonts. The screen is spoken to
    // directly, so Qt itself needs none.
    qputenv("QT_QPA_PLATFORM", "offscreen");
    QGuiApplication app(argc, argv);

    const auto options = parse(app.arguments());
    if (!options) {
        usage(stderr);
        return Misused;
    }
    const auto key = machineKey();
    if (!key) {
        std::fputs("shadowos-sky: the kernel gave no random numbers\n", stderr);
        return 1;
    }
    const passwd *tor = ::getpwnam("tor");
    Watch watch(*key, tor ? uint32_t(tor->pw_uid) : uint32_t(-1), *options);
    std::string why;
    if (!watch.open(&why)) {
        std::fprintf(stderr, "shadowos-sky: %s\n", why.c_str());
        return NoSockets;
    }

    if (options->status)
        return status(watch, *options);
    if (!options->snapshot.isEmpty())
        return snapshot(watch, *options);
    return Background(watch, *options).run(app);
}
