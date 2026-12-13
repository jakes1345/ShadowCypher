#include "Screen.h"

#include <cerrno>
#include <climits>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>
#include <wayland-client.h>

// layer-shell calls one of its arguments "namespace", which C may and C++ may not.
#define namespace namespace_
#include "wlr-layer-shell-unstable-v1-client.h"
#undef namespace
#include "fractional-scale-v1-client.h"
#include "viewporter-client.h"

namespace sky {

namespace {

constexpr size_t BuffersAtMost = 3;

template <typename T> T *as(void *data) { return static_cast<T *>(data); }

}   // namespace

// ── A screen ────────────────────────────────────────────────────────────────

Screen::Screen(Desk *desk, wl_output *output, uint32_t name) : m_desk(desk), m_output(output), m_name(name) {
    static const wl_output_listener listener = {
        .geometry = [](void *, wl_output *, int32_t, int32_t, int32_t, int32_t, int32_t, const char *, const char *, int32_t) {},
        .mode = [](void *, wl_output *, uint32_t, int32_t, int32_t, int32_t) {},
        .done = [](void *data, wl_output *) { as<Screen>(data)->rescaled(); },
        .scale = [](void *data, wl_output *, int32_t factor) { as<Screen>(data)->m_whole = factor > 0 ? factor : 1; },
        .name = [](void *, wl_output *, const char *) {},
        .description = [](void *, wl_output *, const char *) {},
    };
    wl_output_add_listener(m_output, &listener, this);
}

Screen::~Screen() {
    for (Buffer &buffer : m_buffers)
        drop(buffer);
    if (m_frame)
        wl_callback_destroy(m_frame);
    if (m_fraction)
        wp_fractional_scale_v1_destroy(m_fraction);
    if (m_viewport)
        wp_viewport_destroy(m_viewport);
    if (m_layer)
        zwlr_layer_surface_v1_destroy(m_layer);
    if (m_surface)
        wl_surface_destroy(m_surface);
    if (m_output)
        wl_output_destroy(m_output);
}

QSize Screen::pixels() const {
    return QSize(qRound(m_size.width() * m_scale), qRound(m_size.height() * m_scale));
}

void Screen::begin() {
    m_surface = wl_compositor_create_surface(m_desk->m_compositor);
    m_layer = zwlr_layer_shell_v1_get_layer_surface(m_desk->m_shell, m_surface, m_output,
                                                    ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND, "shadowos-sky");
    static const zwlr_layer_surface_v1_listener listener = {
        .configure = [](void *data, zwlr_layer_surface_v1 *, uint32_t serial, uint32_t width, uint32_t height) {
            as<Screen>(data)->configured(serial, width, height);
        },
        .closed = [](void *data, zwlr_layer_surface_v1 *) { as<Screen>(data)->m_ready = false; },
    };
    zwlr_layer_surface_v1_add_listener(m_layer, &listener, this);
    // All of the screen, under everything, in nobody's way, and deaf to the keyboard.
    zwlr_layer_surface_v1_set_size(m_layer, 0, 0);
    zwlr_layer_surface_v1_set_anchor(m_layer, ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM
                                                  | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
    zwlr_layer_surface_v1_set_exclusive_zone(m_layer, -1);
    zwlr_layer_surface_v1_set_keyboard_interactivity(m_layer, ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);

    // Nothing of it takes a click, and nothing behind it needs drawing.
    wl_region *nothing = wl_compositor_create_region(m_desk->m_compositor);
    wl_surface_set_input_region(m_surface, nothing);
    wl_region_destroy(nothing);
    wl_region *everything = wl_compositor_create_region(m_desk->m_compositor);
    wl_region_add(everything, 0, 0, INT32_MAX, INT32_MAX);
    wl_surface_set_opaque_region(m_surface, everything);
    wl_region_destroy(everything);

    // Where the compositor scales by a fraction, it says by how much and is
    // told how large the picture is meant to be shown.
    if (m_desk->m_viewporter && m_desk->m_fractions) {
        m_viewport = wp_viewporter_get_viewport(m_desk->m_viewporter, m_surface);
        m_fraction = wp_fractional_scale_manager_v1_get_fractional_scale(m_desk->m_fractions, m_surface);
        static const wp_fractional_scale_v1_listener scaled = {
            .preferred_scale = [](void *data, wp_fractional_scale_v1 *, uint32_t parts) {
                Screen *screen = as<Screen>(data);
                if (int(parts) != screen->m_parts) {
                    screen->m_parts = int(parts);
                    screen->rescaled();
                }
            },
        };
        wp_fractional_scale_v1_add_listener(m_fraction, &scaled, this);
    }
    wl_surface_commit(m_surface);
}

// Tell the compositor how the pixels map onto the screen, and have them drawn.
void Screen::settle() {
    const bool byFraction = m_viewport && m_parts > 0;
    m_scale = byFraction ? m_parts / 120.0 : qreal(m_whole);
    if (byFraction) {
        wl_surface_set_buffer_scale(m_surface, 1);
        wp_viewport_set_destination(m_viewport, m_size.width(), m_size.height());
    } else {
        wl_surface_set_buffer_scale(m_surface, m_whole);
    }
    m_waiting = QRegion();
    if (m_desk->onReady)
        m_desk->onReady(*this);
}

void Screen::configured(uint32_t serial, uint32_t width, uint32_t height) {
    zwlr_layer_surface_v1_ack_configure(m_layer, serial);
    if (width == 0 || height == 0)
        return;
    const QSize size{int(width), int(height)};
    const bool first = !m_ready;
    m_ready = true;
    if (!first && size == m_size)
        return;
    m_size = size;
    settle();
}

// The scale may have changed: the output's own, or the fraction the compositor prefers.
void Screen::rescaled() {
    if (!m_ready || !m_surface)
        return;
    const qreal scale = m_viewport && m_parts > 0 ? m_parts / 120.0 : qreal(m_whole);
    if (!qFuzzyCompare(scale, m_scale))
        settle();
}

void Screen::drop(Buffer &buffer) {
    if (buffer.buffer)
        wl_buffer_destroy(buffer.buffer);
    if (buffer.memory)
        ::munmap(buffer.memory, buffer.bytes);
    buffer = Buffer();
}

Screen::Buffer *Screen::spare() {
    const QSize want = pixels();
    // A buffer of another size is from before the screen changed.
    for (auto buffer = m_buffers.begin(); buffer != m_buffers.end();) {
        if (buffer->size != want) {
            drop(*buffer);
            buffer = m_buffers.erase(buffer);
        } else {
            ++buffer;
        }
    }
    for (Buffer &buffer : m_buffers)
        if (!buffer.held)
            return &buffer;
    if (m_buffers.size() >= BuffersAtMost || want.isEmpty())
        return nullptr;

    Buffer made;
    made.size = want;
    const int stride = want.width() * 4;
    made.bytes = size_t(stride) * size_t(want.height());
    const int fd = ::memfd_create("shadowos-sky", MFD_CLOEXEC);
    if (fd < 0)
        return nullptr;
    if (::ftruncate(fd, off_t(made.bytes)) != 0) {
        ::close(fd);
        return nullptr;
    }
    made.memory = ::mmap(nullptr, made.bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (made.memory == MAP_FAILED) {
        ::close(fd);
        return nullptr;
    }
    wl_shm_pool *pool = wl_shm_create_pool(m_desk->m_shm, fd, int32_t(made.bytes));
    made.buffer = wl_shm_pool_create_buffer(pool, 0, want.width(), want.height(), stride, WL_SHM_FORMAT_XRGB8888);
    wl_shm_pool_destroy(pool);
    ::close(fd);
    static const wl_buffer_listener listener = {
        .release = [](void *data, wl_buffer *buffer) { as<Screen>(data)->released(buffer); },
    };
    wl_buffer_add_listener(made.buffer, &listener, this);
    made.stale = QRegion(QRect(QPoint(0, 0), want));
    m_buffers.push_back(made);
    return &m_buffers.back();
}

void Screen::show(const QRegion &changed) {
    const QRect all(QPoint(0, 0), pixels());
    m_waiting += changed & all;
    // One frame at a time: the next goes out when the compositor has shown this one.
    if (!m_ready || m_frame || !m_paint || m_waiting.isEmpty())
        return;
    Buffer *buffer = spare();
    if (!buffer)
        return;
    for (Buffer &other : m_buffers)
        other.stale += m_waiting;
    const QRegion todo = buffer->stale & all;
    buffer->stale = QRegion();

    QImage image(static_cast<uchar *>(buffer->memory), all.width(), all.height(), all.width() * 4, QImage::Format_RGB32);
    m_paint(image, todo);

    wl_surface_attach(m_surface, buffer->buffer, 0, 0);
    for (const QRect &rect : m_waiting)
        wl_surface_damage_buffer(m_surface, rect.x(), rect.y(), rect.width(), rect.height());
    m_waiting = QRegion();
    static const wl_callback_listener listener = {
        .done = [](void *data, wl_callback *, uint32_t) { as<Screen>(data)->frame(); },
    };
    m_frame = wl_surface_frame(m_surface);
    wl_callback_add_listener(m_frame, &listener, this);
    wl_surface_commit(m_surface);
    buffer->held = true;
    m_asked = std::chrono::steady_clock::now();
    m_resting = false;
    m_desk->flush();
}

void Screen::frame() {
    wl_callback_destroy(m_frame);
    m_frame = nullptr;
    show(QRegion());
    if (m_desk->onShown)
        m_desk->onShown(*this);
}

bool Screen::hidden() const {
    return m_frame && std::chrono::steady_clock::now() - m_asked > std::chrono::milliseconds(500);
}

// The compositor keeps its own copy of the last frame, so between frames this
// program needs none. The next frame gets new memory, painted from the still
// part, and the compositor is told only what differs from what it shows.
void Screen::rest() {
    m_resting = true;
    for (auto buffer = m_buffers.begin(); buffer != m_buffers.end();) {
        if (buffer->held) {
            ++buffer;
        } else {
            drop(*buffer);
            buffer = m_buffers.erase(buffer);
        }
    }
}

void Screen::released(wl_buffer *which) {
    for (Buffer &buffer : m_buffers)
        if (buffer.buffer == which)
            buffer.held = false;
    if (m_resting && m_waiting.isEmpty())
        rest();
    else
        show(QRegion());
}

// ── The compositor ──────────────────────────────────────────────────────────

Desk::~Desk() {
    m_screens.clear();
    if (m_fractions)
        wp_fractional_scale_manager_v1_destroy(m_fractions);
    if (m_viewporter)
        wp_viewporter_destroy(m_viewporter);
    if (m_shell)
        zwlr_layer_shell_v1_destroy(m_shell);
    if (m_shm)
        wl_shm_destroy(m_shm);
    if (m_compositor)
        wl_compositor_destroy(m_compositor);
    if (m_registry)
        wl_registry_destroy(m_registry);
    if (m_display)
        wl_display_disconnect(m_display);
}

bool Desk::open(std::string *why) {
    m_display = wl_display_connect(nullptr);
    if (!m_display) {
        *why = "no Wayland compositor to draw on";
        return false;
    }
    static const wl_registry_listener listener = {
        .global = [](void *data, wl_registry *, uint32_t name, const char *interface, uint32_t version) {
            as<Desk>(data)->added(name, interface, version);
        },
        .global_remove = [](void *data, wl_registry *, uint32_t name) { as<Desk>(data)->removed(name); },
    };
    m_registry = wl_display_get_registry(m_display);
    wl_registry_add_listener(m_registry, &listener, this);
    if (wl_display_roundtrip(m_display) < 0) {
        *why = "the compositor did not answer";
        return false;
    }
    if (!m_compositor || !m_shm) {
        *why = "the compositor offers no surfaces or no shared memory";
        return false;
    }
    if (!m_shell) {
        *why = "the compositor has no layer-shell, which is how a program becomes the background";
        return false;
    }
    m_started = true;
    for (const auto &screen : m_screens)
        screen->begin();
    // Once more, so that each screen has heard its size before this returns.
    if (wl_display_roundtrip(m_display) < 0) {
        *why = "the compositor went away";
        return false;
    }
    flush();
    return true;
}

void Desk::added(uint32_t name, const char *interface, uint32_t version) {
    const auto bind = [&](const wl_interface *what, uint32_t newest) {
        return wl_registry_bind(m_registry, name, what, version < newest ? version : newest);
    };
    if (!std::strcmp(interface, wl_compositor_interface.name) && version >= 4) {
        m_compositor = static_cast<wl_compositor *>(bind(&wl_compositor_interface, 4));
    } else if (!std::strcmp(interface, wl_shm_interface.name)) {
        m_shm = static_cast<wl_shm *>(bind(&wl_shm_interface, 1));
    } else if (!std::strcmp(interface, zwlr_layer_shell_v1_interface.name)) {
        m_shell = static_cast<zwlr_layer_shell_v1 *>(bind(&zwlr_layer_shell_v1_interface, 3));
    } else if (!std::strcmp(interface, wp_viewporter_interface.name)) {
        m_viewporter = static_cast<wp_viewporter *>(bind(&wp_viewporter_interface, 1));
    } else if (!std::strcmp(interface, wp_fractional_scale_manager_v1_interface.name)) {
        m_fractions = static_cast<wp_fractional_scale_manager_v1 *>(bind(&wp_fractional_scale_manager_v1_interface, 1));
    } else if (!std::strcmp(interface, wl_output_interface.name) && version >= 2) {
        auto *output = static_cast<wl_output *>(bind(&wl_output_interface, 2));
        m_screens.push_back(std::make_unique<Screen>(this, output, name));
        // A screen plugged in later starts at once; the first ones wait until
        // everything the compositor offers is known.
        if (m_started) {
            m_screens.back()->begin();
            flush();
        }
    }
}

void Desk::removed(uint32_t name) {
    for (auto screen = m_screens.begin(); screen != m_screens.end(); ++screen) {
        if ((*screen)->m_name != name)
            continue;
        if (onGone)
            onGone(**screen);
        m_screens.erase(screen);
        return;
    }
}

int Desk::fd() const {
    return wl_display_get_fd(m_display);
}

pid_t Desk::compositor() const {
    ucred peer{};
    socklen_t size = sizeof peer;
    if (!m_display || ::getsockopt(wl_display_get_fd(m_display), SOL_SOCKET, SO_PEERCRED, &peer, &size) != 0)
        return 0;
    return peer.pid;
}

void Desk::flush() {
    if (m_display)
        wl_display_flush(m_display);
}

bool Desk::read() {
    while (wl_display_prepare_read(m_display) != 0)
        if (wl_display_dispatch_pending(m_display) < 0)
            return false;
    if (wl_display_flush(m_display) < 0 && errno != EAGAIN) {
        wl_display_cancel_read(m_display);
        return false;
    }
    if (wl_display_read_events(m_display) < 0)
        return false;
    if (wl_display_dispatch_pending(m_display) < 0)
        return false;
    flush();
    return true;
}

}   // namespace sky
