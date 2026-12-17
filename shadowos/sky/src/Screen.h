// The desktop's background, one surface on each screen.
//
// This speaks to the compositor directly: wl_shm for the pixels and
// wlr-layer-shell to be put behind every window, which is what swaybg does.
// Pixels in shared memory need no GPU, so this works wherever the desktop
// does. The compositor is only handed the part of a frame that changed, and
// only when it has shown the frame before.
#pragma once

#include <QImage>
#include <QRegion>
#include <QSize>
#include <chrono>
#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

struct wl_buffer;
struct wl_callback;
struct wl_compositor;
struct wl_display;
struct wl_output;
struct wl_registry;
struct wl_shm;
struct wl_surface;
struct wp_fractional_scale_manager_v1;
struct wp_fractional_scale_v1;
struct wp_viewport;
struct wp_viewporter;
struct zwlr_layer_shell_v1;
struct zwlr_layer_surface_v1;

namespace sky {

class Desk;

class Screen {
public:
    Screen(Desk *desk, wl_output *output, uint32_t name);
    ~Screen();
    Screen(const Screen &) = delete;
    Screen &operator=(const Screen &) = delete;

    bool ready() const { return m_ready; }
    QSize size() const { return m_size; }       // as the compositor counts: before scaling
    qreal scale() const { return m_scale; }
    QSize pixels() const;

    // Makes `todo` (in pixels) of a frame what it should be. The rest of the
    // frame already is, and is to be left alone.
    using Paint = std::function<void(QImage &frame, const QRegion &todo)>;
    void setPaint(Paint paint) { m_paint = std::move(paint); }

    // These pixels have changed. They reach the screen now, or as soon as the
    // compositor is ready for another frame.
    void show(const QRegion &changed);

    // A frame is with the compositor, which has not said yet that it showed it.
    bool busy() const { return m_frame != nullptr; }
    // It has not said so for a while: the background is covered, or the screen is off.
    bool hidden() const;
    // Nothing is going to change for now: give back the memory frames are drawn in.
    void rest();

    void *user = nullptr;       // whatever the owner keeps for this screen

private:
    friend class Desk;
    struct Buffer {
        wl_buffer *buffer = nullptr;
        void *memory = nullptr;
        size_t bytes = 0;
        QSize size;
        bool held = false;      // the compositor is reading it
        QRegion stale;          // what has changed since it was last painted
    };

    void begin();
    void configured(uint32_t serial, uint32_t width, uint32_t height);
    void settle();
    void rescaled();
    void frame();
    void released(wl_buffer *buffer);
    Buffer *spare();
    void drop(Buffer &buffer);

    Desk *m_desk;
    wl_output *m_output;
    uint32_t m_name;
    wl_surface *m_surface = nullptr;
    zwlr_layer_surface_v1 *m_layer = nullptr;
    wp_viewport *m_viewport = nullptr;
    wp_fractional_scale_v1 *m_fraction = nullptr;
    wl_callback *m_frame = nullptr;
    int m_whole = 1;            // the scale the output announces
    int m_parts = 0;            // the scale the compositor prefers, in 120ths; 0 until it says
    QSize m_size;
    qreal m_scale = 1;
    bool m_ready = false;
    std::vector<Buffer> m_buffers;
    QRegion m_waiting;          // changed, and not yet shown
    std::chrono::steady_clock::time_point m_asked;     // when the frame the compositor has was sent
    bool m_resting = false;
    Paint m_paint;
};

// The connection to the compositor.
class Desk {
public:
    Desk() = default;
    ~Desk();
    Desk(const Desk &) = delete;
    Desk &operator=(const Desk &) = delete;

    bool open(std::string *why);
    int fd() const;
    // The process at the other end, or 0 when the kernel will not say.
    pid_t compositor() const;
    // Take what the compositor has sent. False when it has gone away.
    bool read();
    void flush();

    const std::vector<std::unique_ptr<Screen>> &screens() const { return m_screens; }

    // A screen has its size, or a new one: everything on it is to be drawn.
    std::function<void(Screen &)> onReady;
    std::function<void(Screen &)> onGone;
    // The compositor has shown a frame and will take another.
    std::function<void(Screen &)> onShown;

private:
    friend class Screen;
    void added(uint32_t name, const char *interface, uint32_t version);
    void removed(uint32_t name);

    wl_display *m_display = nullptr;
    wl_registry *m_registry = nullptr;
    wl_compositor *m_compositor = nullptr;
    wl_shm *m_shm = nullptr;
    zwlr_layer_shell_v1 *m_shell = nullptr;
    wp_viewporter *m_viewporter = nullptr;
    wp_fractional_scale_manager_v1 *m_fractions = nullptr;
    bool m_started = false;
    std::vector<std::unique_ptr<Screen>> m_screens;
};

}   // namespace sky
