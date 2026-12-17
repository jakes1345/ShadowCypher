#include "Picture.h"

#include <QFont>
#include <QHash>
#include <QPainter>
#include <QPainterPath>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <unordered_map>

namespace sky {

namespace {

// Where things are, as parts of the picture's height.
constexpr double Horizon = 0.78;
constexpr double Row = 0.905;           // the machine's light and the lanterns

const QColor Starlight(214, 226, 255);
const QColor Amber(255, 176, 84);       // a connection in the clear
const QColor Rose(255, 126, 182);       // somebody connected to this machine
const QColor Pale(150, 160, 182);       // asked and not answered
const QColor Hearth(255, 214, 170);     // a machine of the local network
const QColor Ink(176, 188, 206);        // the names

uint32_t scramble(uint32_t x) {
    x ^= x >> 16; x *= 0x7feb352dU;
    x ^= x >> 15; x *= 0x846ca68bU;
    x ^= x >> 16;
    return x;
}
double chance(uint32_t x) { return scramble(x) / 4294967296.0; }

double smooth(double t) {
    t = std::clamp(t, 0.0, 1.0);
    return t * t * (3 - 2 * t);
}

// Soft noise for the haze in the sky: random values on a grid, blended.
double haze(double x, double y, uint32_t seed) {
    const int xi = int(std::floor(x)), yi = int(std::floor(y));
    const double fx = smooth(x - xi), fy = smooth(y - yi);
    const auto at = [seed](int gx, int gy) { return chance(uint32_t(gx) * 73856093U ^ uint32_t(gy) * 19349663U ^ seed); };
    const double top = at(xi, yi) + (at(xi + 1, yi) - at(xi, yi)) * fx;
    const double bottom = at(xi, yi + 1) + (at(xi + 1, yi + 1) - at(xi, yi + 1)) * fx;
    return top + (bottom - top) * fy;
}
double layered(double x, double y, uint32_t seed) {
    return haze(x, y, seed) * 0.55 + haze(x * 2.1, y * 2.1, seed + 1) * 0.30 + haze(x * 4.3, y * 4.3, seed + 2) * 0.15;
}

QColor mixed(const QColor &a, const QColor &b, double t) {
    return QColor(int(a.red() + (b.red() - a.red()) * t), int(a.green() + (b.green() - a.green()) * t),
                  int(a.blue() + (b.blue() - a.blue()) * t));
}

QColor faint(QColor colour, double alpha) {
    colour.setAlphaF(float(std::clamp(alpha, 0.0, 1.0)));
    return colour;
}

// Light, added straight to the pixels of a picture.
//
// Everything in the sky is light on darkness: a glow, a thread, a glint. Qt's
// painter can draw all of them and takes about ten times as long as this
// does, which matters for a picture that is drawn again whenever a connection
// changes. Lengths are in the picture's own units, as everywhere else.
class Light {
public:
    Light(QImage *image, qreal scale)
        : m_bits(reinterpret_cast<QRgb *>(image->bits())), m_stride(size_t(image->bytesPerLine()) / 4),
          m_w(image->width()), m_h(image->height()), m_scale(float(scale)) {}

    // How a round light falls off from its middle to its rim.
    enum Fall {
        Glow,   // bright in the middle, a wide faint skirt
        Even,   // steadily
        Bead,   // a hard bright middle
    };

    // A round light, or an oval one. `inner` is its colour in the middle,
    // which turns into `outer` on the way out. Nothing of it is drawn above
    // the height `below`.
    void round(const QPointF &centre, double rx, double ry, const QColor &inner, const QColor &outer,
               double alpha, Fall fall, double below = -1e9) {
        const float cx = float(centre.x()) * m_scale, cy = float(centre.y()) * m_scale;
        const float ax = float(rx) * m_scale, ay = float(ry) * m_scale;
        if (ax <= 0 || ay <= 0 || alpha <= 0)
            return;
        const float ir = inner.red(), ig = inner.green(), ib = inner.blue();
        const float dr = outer.red() - ir, dg = outer.green() - ig, db = outer.blue() - ib;
        const float turn = fall == Bead ? 1 / 0.28f : 1;
        const int top = std::max({0, int(std::floor(cy - ay)), int(std::ceil(float(below) * m_scale))});
        const int bottom = std::min(m_h - 1, int(std::ceil(cy + ay)));
        for (int y = top; y <= bottom; ++y) {
            const float ny = (y + 0.5f - cy) / ay;
            if (ny <= -1 || ny >= 1)
                continue;
            const float half = ax * std::sqrt(1 - ny * ny);
            const int left = std::max(0, int(std::floor(cx - half))), right = std::min(m_w - 1, int(std::ceil(cx + half)));
            for (int x = left; x <= right; ++x) {
                const float nx = (x + 0.5f - cx) / ax;
                const float d = std::sqrt(nx * nx + ny * ny);
                if (d >= 1)
                    continue;
                const float f = strength(fall, d) * float(alpha);
                const float k = std::min(d * turn, 1.0f);
                add(x, y, (ir + dr * k) * f, (ig + dg * k) * f, (ib + db * k) * f);
            }
        }
    }
    void glow(const QPointF &centre, double radius, const QColor &colour, double alpha) {
        round(centre, radius, radius, colour, colour, alpha, Glow);
    }

    // A filled dot with a clean edge.
    void dot(const QPointF &centre, double radius, const QColor &colour, double alpha) {
        ring(centre, 0, radius * 2, colour, alpha);
    }
    // A circle drawn `width` thick.
    void ring(const QPointF &centre, double radius, double width, const QColor &colour, double alpha) {
        const float cx = float(centre.x()) * m_scale, cy = float(centre.y()) * m_scale;
        const float r = float(radius) * m_scale, half = float(width) * m_scale / 2, reach = r + half + 1;
        const float cr = colour.red() * float(alpha), cg = colour.green() * float(alpha), cb = colour.blue() * float(alpha);
        const int top = std::max(0, int(std::floor(cy - reach))), bottom = std::min(m_h - 1, int(std::ceil(cy + reach)));
        const int left = std::max(0, int(std::floor(cx - reach))), right = std::min(m_w - 1, int(std::ceil(cx + reach)));
        for (int y = top; y <= bottom; ++y) {
            for (int x = left; x <= right; ++x) {
                const float d = std::hypot(x + 0.5f - cx, y + 0.5f - cy);
                const float cover = std::min(half + 0.5f - std::fabs(d - r), 1.0f);
                if (cover > 0)
                    add(x, y, cr * cover, cg * cover, cb * cover);
            }
        }
    }

    // A straight line that is `alphaA` strong at one end, `alphaMid` halfway
    // and `alphaB` at the other end. Its ends are rounded unless it carries on.
    void line(const QPointF &a, const QPointF &b, double width, const QColor &colour,
              double alphaA, double alphaMid, double alphaB, bool rounded = true) {
        const QPointF mid = (a + b) / 2;
        const float half = float(width) * m_scale / 2;
        const Tone from = tone(colour, alphaA), middle = tone(colour, alphaMid), to = tone(colour, alphaB);
        piece(a, mid, half, from, middle, rounded, false, 0, 0, 0);
        piece(mid, b, half, middle, to, false, rounded, 0, 0, 0);
    }

    // A thread along its whole length: `near` at this machine's end turning
    // into `far`, in dashes `on` long and `off` apart where `on` is not 0.
    void thread(const Thread &thread, double width, const QColor &near, double alphaNear,
                const QColor &far, double alphaFar, double on = 0, double off = 0) {
        const int last = int(thread.points.size()) - 1;
        if (last < 1 || thread.along[last] <= 0)
            return;
        const float half = float(width) * m_scale / 2;
        const auto at = [&](int i) {
            // The near colour has gone by 45% of the way.
            const double k = std::min(thread.along[i] / thread.along[last] / 0.45, 1.0);
            return tone(mixed(near, far, k), alphaNear + (alphaFar - alphaNear) * k);
        };
        Tone from = at(0);
        for (int i = 0; i < last; ++i) {
            const Tone to = at(i + 1);
            piece(thread.points[i], thread.points[i + 1], half, from, to, i == 0, i + 1 == last,
                  float(thread.along[i]) * m_scale, float(on) * m_scale, float(off) * m_scale);
            from = to;
        }
    }

private:
    struct Tone { float r, g, b; };     // a colour times its strength
    static Tone tone(const QColor &colour, double alpha) {
        const float a = float(std::clamp(alpha, 0.0, 1.0));
        return {colour.red() * a, colour.green() * a, colour.blue() * a};
    }

    static float strength(Fall fall, float d) {
        switch (fall) {
        case Glow:
            if (d < 0.22f)
                return 1 - d * (0.58f / 0.22f);
            if (d < 0.55f)
                return 0.42f - (d - 0.22f) * (0.32f / 0.33f);
            return 0.10f * (1 - d) / 0.45f;
        case Bead:
            if (d < 0.28f)
                return 1 - d * (0.38f / 0.28f);
            return 0.62f * (1 - d) / 0.72f;
        case Even:
            break;
        }
        return 1 - d;
    }

    // One straight piece, `half` its half width in pixels, `along` how far
    // into its line it starts. An end is rounded where the line ends there.
    void piece(const QPointF &a, const QPointF &b, float half, const Tone &from, const Tone &to,
               bool roundA, bool roundB, float along, float on, float off) {
        const float x0 = float(a.x()) * m_scale, y0 = float(a.y()) * m_scale;
        const float x1 = float(b.x()) * m_scale, y1 = float(b.y()) * m_scale;
        const float dx = x1 - x0, dy = y1 - y0, length = std::hypot(dx, dy);
        if (length < 1e-4f)
            return;
        const float ux = dx / length, uy = dy / length, reach = half + 1;
        const int top = std::max(0, int(std::floor(std::min(y0, y1) - reach)));
        const int bottom = std::min(m_h - 1, int(std::ceil(std::max(y0, y1) + reach)));
        const float leftmost = std::min(x0, x1) - reach, rightmost = std::max(x0, x1) + reach;
        for (int y = top; y <= bottom; ++y) {
            const float py = y + 0.5f - y0;
            float lo = leftmost, hi = rightmost;
            if (std::fabs(uy) > 0.05f) {
                // Where the line crosses this row, and how wide it is there.
                const float crossing = x0 + py * dx / dy, wide = reach / std::fabs(uy);
                lo = std::max(lo, crossing - wide);
                hi = std::min(hi, crossing + wide);
            }
            const int left = std::max(0, int(std::floor(lo))), right = std::min(m_w - 1, int(std::ceil(hi)));
            for (int x = left; x <= right; ++x) {
                const float px = x + 0.5f - x0;
                float t = px * ux + py * uy, d;
                if (t < 0) {
                    if (!roundA)
                        continue;
                    d = std::hypot(px, py);
                    t = 0;
                } else if (t > length) {
                    if (!roundB)
                        continue;
                    d = std::hypot(x + 0.5f - x1, y + 0.5f - y1);
                    t = length;
                } else {
                    d = std::fabs(px * uy - py * ux);
                }
                float cover = std::min(half + 0.5f - d, 1.0f);
                if (cover <= 0)
                    continue;
                if (on > 0) {
                    const float phase = std::fmod(along + t, on + off);
                    const float inDash = std::min(phase, on - phase) + 0.5f;
                    if (inDash <= 0)
                        continue;
                    cover *= std::min(inDash, 1.0f);
                }
                const float k = t / length;
                add(x, y, (from.r + (to.r - from.r) * k) * cover, (from.g + (to.g - from.g) * k) * cover,
                    (from.b + (to.b - from.b) * k) * cover);
            }
        }
    }

    // Faint light is less than one step of what a pixel can hold. Rounding it
    // the same way everywhere would show as rings; rounding it up in some
    // pixels and down in others, by a pattern that never changes, does not.
    void add(int x, int y, float r, float g, float b) {
        uint32_t h = uint32_t(x) * 0x9E3779B1U ^ uint32_t(y) * 0x85EBCA77U;
        h ^= h >> 15;
        h *= 0x2C1B3C6DU;
        const float lift = (h >> 24) / 256.0f;
        QRgb &pixel = m_bits[size_t(y) * m_stride + size_t(x)];
        pixel = qRgb(std::min(255, qRed(pixel) + int(r + lift)), std::min(255, qGreen(pixel) + int(g + lift)),
                     std::min(255, qBlue(pixel) + int(b + lift)));
    }

    QRgb *m_bits;
    size_t m_stride;
    int m_w, m_h;
    float m_scale;
};

Thread strand(const QPointF &from, const QPointF &to, double sway) {
    const double dx = to.x() - from.x(), dy = from.y() - to.y();
    const QPointF c1(from.x() + sway * 0.4, from.y() - 0.55 * dy);
    const QPointF c2(to.x() - 0.22 * dx + sway, to.y() + 0.28 * dy);
    Thread thread;
    const int steps = 44;
    thread.points.reserve(steps + 1);
    thread.along.reserve(steps + 1);
    qreal length = 0;
    for (int i = 0; i <= steps; ++i) {
        const double t = double(i) / steps, u = 1 - t;
        const QPointF point = u * u * u * from + 3 * u * u * t * c1 + 3 * u * t * t * c2 + t * t * t * to;
        if (i > 0)
            length += std::hypot(point.x() - thread.points.last().x(), point.y() - thread.points.last().y());
        thread.points.append(point);
        thread.along.append(length);
    }
    return thread;
}

}   // namespace

QColor accentOf(Mode mode) {
    switch (mode) {
    case Mode::Privacy: return QColor(0xF4, 0xA2, 0x61);
    case Mode::Ghost:   return QColor(0xE6, 0x39, 0x46);
    case Mode::Dev:     return QColor(0x58, 0xA6, 0xFF);
    case Mode::Gaming:  return QColor(0xBC, 0x8C, 0xFF);
    case Mode::Pentest: return QColor(0xE6, 0x39, 0x46);
    case Mode::Normal:  break;
    }
    return QColor(0x00, 0xE0, 0xA4);
}

void Picture::resize(QSize size, qreal scale) {
    if (size == m_size && qFuzzyCompare(scale, m_scale))
        return;
    m_size = size;
    m_scale = scale;
    m_backdrop = QImage();
}

QPointF Picture::star(const Place &place) const {
    const double w = m_size.width(), h = m_size.height();
    const double top = std::max(64.0, 0.07 * h), bottom = (Horizon - 0.12) * h;
    return QPointF(0.04 * w + 0.92 * w * place.x, top + (bottom - top) * place.y);
}

QPointF Picture::shore(const Place &place) const {
    const double w = m_size.width(), h = m_size.height();
    return QPointF(0.06 * w + 0.88 * w * place.x, Horizon * h - 1.5);
}

QPointF Picture::machine() const {
    return QPointF(m_size.width() / 2.0, Row * m_size.height());
}

QPointF Picture::knot() const {
    return QPointF(m_size.width() / 2.0, (Horizon - 0.06) * m_size.height());
}

// The night and the water: everything that is there with no connection at all.
const QImage &Picture::backdrop(Mode mode) {
    const QSize px = pixels();
    if (!m_backdrop.isNull() && m_backdrop.size() == px && m_backdropMode == mode)
        return m_backdrop;
    m_backdropMode = mode;
    m_backdrop = QImage(px, QImage::Format_RGB32);

    const int W = px.width(), H = px.height();
    const float horizon = float(Horizon * H);
    const QColor accent = accentOf(mode);
    // The light along the horizon leans towards the mode's colour and stays
    // mostly the blue of a night sky.
    const float air[3] = {accent.red() * 0.30f + 34 * 0.70f, accent.green() * 0.30f + 62 * 0.70f,
                          accent.blue() * 0.30f + 118 * 0.70f};
    const float top[3] = {3, 5, 10}, mid[3] = {6, 10, 20}, low[3] = {11, 19, 35};
    const float near[3] = {7, 12, 23}, deep[3] = {2, 3, 6};
    const float wispy[3] = {12, 17, 26};

    // What changes slowly from one pixel to the next is worked out on a grid
    // and spread between its points: the wisps in the sky, and how the
    // picture darkens towards its corners.
    constexpr int Step = 8;
    const int gw = W / Step + 2, gh = H / Step + 2;
    std::vector<float> wisps(size_t(gw) * size_t(gh)), dims(size_t(gw) * size_t(gh));
    for (int gy = 0; gy < gh; ++gy) {
        for (int gx = 0; gx < gw; ++gx) {
            const double u = double(gx * Step) / W, v = double(gy * Step) / H;
            wisps[size_t(gy) * gw + gx] = float(std::pow(layered(u * 5.0 + 3.7, v * 9.0 + 1.3, 77), 2.4));
            const double fromCentre = std::hypot((u - 0.5) * 1.15, v - 0.55);
            dims[size_t(gy) * gw + gx] = float(1 - 0.34 * std::pow(std::min(fromCentre / 0.75, 1.0), 2.2));
        }
    }
    // Brighter towards the middle of the horizon.
    std::vector<float> across(size_t(W), 0);
    for (int x = 0; x < W; ++x)
        across[size_t(x)] = float(0.62 + 0.38 * std::exp(-std::pow((double(x) / W - 0.5) / 0.46, 2)));

    std::vector<float> wispRow(size_t(gw), 0), dimRow(size_t(gw), 0), ripples(size_t(gw), 0);
    for (int y = 0; y < H; ++y) {
        const size_t above = size_t(y / Step) * gw, under = above + gw;
        const float fy = float(y % Step) / Step;
        for (int gx = 0; gx < gw; ++gx) {
            wispRow[gx] = wisps[above + gx] + (wisps[under + gx] - wisps[above + gx]) * fy;
            dimRow[gx] = dims[above + gx] + (dims[under + gx] - dims[above + gx]) * fy;
        }
        const bool sky = y < horizon;
        float base[3], lift[3], more[3];
        if (sky) {
            const double t = y / horizon;
            const double a = smooth(t / 0.62), b = smooth((t - 0.40) / 0.60);
            const double glowing = std::exp(-std::pow((1 - t) / 0.17, 2));
            for (int k = 0; k < 3; ++k) {
                const double high = top[k] + (mid[k] - top[k]) * a;
                base[k] = float(high + (low[k] - high) * b);
                lift[k] = float(air[k] * 0.20 * glowing);
                more[k] = float(wispy[k] * (0.30 + 0.70 * t));
            }
        } else {
            const double d = (y - horizon) / (H - horizon);
            const double sink = smooth(std::pow(d, 0.55)), mirrored = std::exp(-d / 0.11), calm = std::exp(-d * 2.4);
            for (int k = 0; k < 3; ++k) {
                base[k] = float(near[k] + (deep[k] - near[k]) * sink);
                lift[k] = float(air[k] * 0.13 * mirrored);
                more[k] = air[k] * 0.07f;
            }
            // Long thin ripples, closer together towards the horizon.
            for (int gx = 0; gx < gw; ++gx)
                ripples[gx] = float((haze(double(gx * Step) / W * 2.2 + 9.1, std::sqrt(d) * 46.0, 191) - 0.5) * calm);
        }
        const std::vector<float> &slow = sky ? wispRow : ripples;
        QRgb *line = reinterpret_cast<QRgb *>(m_backdrop.scanLine(y));
        for (int x = 0; x < W; ++x) {
            const int gx = x / Step;
            const float fx = float(x % Step) / Step;
            const float s = slow[gx] + (slow[gx + 1] - slow[gx]) * fx;
            const float dim = dimRow[gx] + (dimRow[gx + 1] - dimRow[gx]) * fx;
            // Grain, so that the slow gradients do not show as bands.
            const float grain = scramble(uint32_t(x) * 1973U + uint32_t(y) * 9277U + 26699U) * (2.4f / 4294967296.0f) - 1.2f;
            int v[3];
            for (int k = 0; k < 3; ++k)
                v[k] = std::clamp(int((base[k] + lift[k] * across[size_t(x)] + more[k] * s) * dim + grain + 0.5f), 0, 255);
            line[x] = qRgb(v[0], v[1], v[2]);
        }
    }

    // The far shore: a low dark line between sky and water.
    QPainter p(&m_backdrop);
    p.setRenderHint(QPainter::Antialiasing);
    QPainterPath land;
    land.moveTo(0, horizon + 1.5 * m_scale);
    for (int x = 0; x <= W; x += 3) {
        const double u = double(x) / W;
        const double rise = (0.0025 + 0.013 * std::pow(layered(u * 7.0, 0.5, 311), 1.6)) * H;
        land.lineTo(x, horizon - rise);
    }
    land.lineTo(W, horizon + 1.5 * m_scale);
    land.closeSubpath();
    p.fillPath(land, QColor(2, 3, 6));
    return m_backdrop;
}

void Picture::still(QImage *image, const Sky &sky, bool labels) {
    if (pixels().isEmpty()) {       // not on a screen yet: there is nothing to draw into
        *image = QImage();
        m_threads.clear();
        return;
    }
    const QImage &back = backdrop(sky.mode());
    if (image->size() != back.size() || image->format() != QImage::Format_RGB32)
        *image = QImage(back.size(), QImage::Format_RGB32);
    for (int y = 0; y < back.height(); ++y)
        std::memcpy(image->scanLine(y), back.constScanLine(y), size_t(back.width()) * 4);

    const double w = m_size.width(), h = m_size.height();
    const Mode mode = sky.mode();
    const bool tor = throughTor(mode);
    const QColor accent = accentOf(mode);
    const double horizon = Horizon * h;
    Light light(image, m_scale);

    // ── The places ──────────────────────────────────────────────────────────
    uint32_t count = 0;
    for (const auto &[address, host] : sky.hosts()) {
        ++count;
        const bool live = host.live > 0;
        const double ember = 0.10 + 0.45 * std::pow(1 - sky.faded(host), 2);
        const int weight = host.carried < 1000 ? 0 : std::clamp(int(std::log10(double(host.carried))) - 3, 0, 5);

        if (host.reach == Reach::Near) {
            const QPointF at = shore(host.place);
            if (live)
                light.glow(at, 9, Hearth, 0.55);
            light.glow(at, 3.2, Hearth, live ? 0.95 : ember);
            const double onWater = live ? 0.30 : ember * 0.25;
            light.line(at + QPointF(0, 3), at + QPointF(0, 16), 1.4, Hearth, onWater, onWater / 2, 0);
            continue;
        }

        // Ghost mode shows the way out and nothing of where it leads.
        if (host.veiled && mode == Mode::Ghost)
            continue;
        const QPointF at = star(host.place);
        if (host.veiled) {
            // Reached through Tor: known to this machine, and it cannot see back.
            light.ring(at, 3.4, 1.0, Starlight, live ? 0.42 : ember * 0.5);
            continue;
        }
        const QColor tint = host.guard ? mixed(accent, Qt::white, 0.35) : host.inbound ? Rose : host.open ? Amber : Starlight;
        const double core = 1.25 + 0.40 * weight;
        const double bright = live ? 1.0 : ember;
        if (live) {
            light.glow(at, core * 9.0, tint, 0.26);
            if (weight >= 2) {
                // The cross a bright star has in a photograph.
                const double reach = core * (4.5 + weight);
                light.line(at - QPointF(reach, 0), at + QPointF(reach, 0), 0.8, tint, 0, 0.55, 0);
                light.line(at - QPointF(0, reach), at + QPointF(0, reach), 0.8, tint, 0, 0.55, 0);
            }
        }
        light.glow(at, core * 3.4, tint, 0.85 * bright);
        light.dot(at, core * 0.72, mixed(tint, Qt::white, 0.6), bright);

        // Its light on the water: a soft smear below the horizon, and a few
        // glints where a ripple catches it.
        const double column = (0.040 + 0.016 * weight) * h * bright;
        light.round(QPointF(at.x(), horizon + 2), 2.2 + core, column, tint, tint, 0.20 * bright, Light::Glow, horizon + 1.5);
        for (int i = 0; live && i < 2 + weight; ++i) {
            const double down = chance(count * 131U + uint32_t(i) * 7U);
            const double y = horizon + 5 + down * down * column * 1.4;
            const double width = 3.0 + 6.0 * chance(count * 977U + uint32_t(i) * 31U);
            const double x = at.x() + (chance(count * 419U + uint32_t(i) * 53U) - 0.5) * 6.0;
            light.line(QPointF(x - width / 2, y), QPointF(x + width / 2, y), 1.0, tint, 0, 0.24 * (1 - down), 0);
        }
    }

    // ── The lanterns ────────────────────────────────────────────────────────
    std::vector<std::pair<uint64_t, std::string>> order;
    for (const auto &[name, program] : sky.programs())
        order.emplace_back(program.arrived, name);
    std::sort(order.begin(), order.end());
    double spacing = std::clamp(w * 0.085, 96.0, 190.0);
    const int aSide = int((order.size() + 1) / 2);
    if (aSide * spacing > w * 0.44)
        spacing = w * 0.44 / aSide;
    std::map<std::string, QPointF> lanterns;
    for (size_t i = 0; i < order.size(); ++i) {
        // Right of the machine's light, then left, then further right, and so on.
        const double side = i % 2 == 0 ? 1 : -1;
        const double out = double(i / 2 + 1);
        lanterns[order[i].second] = QPointF(w / 2 + side * out * spacing, Row * h);
    }

    // ── The threads ─────────────────────────────────────────────────────────
    m_threads.clear();
    std::map<std::pair<std::string, Address>, int> strands;
    for (const auto &[cookie, link] : sky.links()) {
        const auto host = sky.hosts().find(link.host);
        if (host == sky.hosts().end())
            continue;
        const auto lantern = lanterns.find(link.program);
        const QPointF home = lantern == lanterns.end() ? machine() : lantern->second;
        const QPointF far = host->second.reach == Reach::Near ? shore(host->second.place) : star(host->second.place);

        // Several connections of one program to one place lie side by side.
        const int nth = strands[{link.program, link.host}]++;
        const double sway = nth == 0 ? 0 : (nth % 2 ? 1 : -1) * ((nth + 1) / 2) * 5.0;

        Thread thread;
        QColor tint;
        if (link.guard) {
            thread = strand(knot(), far, sway);
            tint = mixed(accent, Qt::white, 0.35);
        } else if (link.veiled) {
            thread = strand(home, knot(), sway);
            tint = accent;
        } else {
            thread = strand(home, far, sway);
            tint = link.reaching ? Pale : link.inbound ? Rose : link.seal == Seal::Open ? Amber : Starlight;
        }
        thread.cookie = cookie;
        thread.tint = tint;
        thread.fresh = link.fresh;
        // What cannot be counted, or has not been answered, shows no flow.
        thread.up = link.counted && !link.reaching ? link.up : 0;
        thread.down = link.counted && !link.reaching ? link.down : 0;

        static const double strength[4] = {0.15, 0.27, 0.42, 0.60};
        const double alpha = link.reaching ? 0.16 : strength[std::clamp(link.level, 0, 3)];
        // A busy thread has a faint light about it.
        if (link.level >= 2 && !link.reaching)
            light.thread(thread, 5.0, tint, 0.05 * link.level, tint, 0.05 * link.level);
        // From the colour of this machine at the near end to the place's own
        // at the far end. Broken where nothing has answered, dotted where the
        // kernel keeps no count of what is carried.
        const double width = link.level >= 3 ? 1.5 : link.level == 2 ? 1.25 : 1.0;
        const double on = link.reaching ? 3.0 : link.datagram ? 1.6 : 0, off = link.reaching ? 5.0 : 3.2;
        light.thread(thread, width, mixed(accent, tint, 0.35), alpha * 0.85, tint, alpha, on, off);
        m_threads.push_back(std::move(thread));
    }

    // ── Tor, where everything goes through it ───────────────────────────────
    if (tor) {
        const QPointF at = knot();
        light.glow(at, 26, accent, 0.30);
        const double rings[3][2] = {{5.5, 0.85}, {10.0, 0.45}, {14.5, 0.22}};
        for (const auto &ring : rings)
            light.ring(at, ring[0], 1.1, accent, ring[1]);
    }

    // ── This machine, and the programs beside it ────────────────────────────
    const auto lit = [&](const QPointF &at, double radius, double strength) {
        light.glow(at, radius, accent, 0.42 * strength);
        light.glow(at, radius * 0.22, mixed(accent, Qt::white, 0.7), 0.95 * strength);
        // On the water under it.
        light.round(at + QPointF(0, radius * 0.42), radius * 1.3, radius * 1.3 * 0.16, accent, accent,
                    0.20 * strength, Light::Even);
    };
    // The quay the lanterns stand on: what ties them to the machine.
    if (!lanterns.empty()) {
        double left = machine().x(), right = left;
        for (const auto &[name, at] : lanterns) {
            left = std::min(left, at.x());
            right = std::max(right, at.x());
        }
        const double y = Row * h, fade = (right - left + 92) * 0.10;
        light.line(QPointF(left - 46, y), QPointF(left - 46 + fade, y), 1.0, accent, 0, 0.10, 0.20, false);
        light.line(QPointF(left - 46 + fade, y), QPointF(right + 46 - fade, y), 1.0, accent, 0.20, 0.20, 0.20, false);
        light.line(QPointF(right + 46 - fade, y), QPointF(right + 46, y), 1.0, accent, 0.20, 0.10, 0, false);
    }
    lit(machine(), 30, 1.0);
    for (const auto &[name, at] : lanterns)
        lit(at, 19, sky.programs().at(name).live > 0 ? 0.85 : 0.35);

    // ── The names ───────────────────────────────────────────────────────────
    if (!labels)
        return;
    QPainter p(image);
    p.scale(m_scale, m_scale);
    p.setRenderHints(QPainter::Antialiasing | QPainter::TextAntialiasing);
    // The desktop's own font, by the name ShadowOS has it under and by the
    // name it goes by elsewhere; failing both, whatever is monospaced.
    QFont font;
    font.setFamilies({QStringLiteral("JetBrainsMono Nerd Font"), QStringLiteral("JetBrains Mono"), QStringLiteral("monospace")});
    font.setStyleHint(QFont::Monospace);
    font.setPixelSize(11);
    font.setLetterSpacing(QFont::AbsoluteSpacing, 0.6);
    p.setFont(font);
    if (tor) {
        p.setPen(faint(Ink, 0.55));
        p.drawText(QRectF(knot().x() + 22, knot().y() - 9, 80, 18), Qt::AlignLeft | Qt::AlignVCenter, QStringLiteral("tor"));
    }
    for (const auto &[name, at] : lanterns) {
        p.setPen(faint(Ink, sky.programs().at(name).live > 0 ? 0.58 : 0.30));
        p.drawText(QRectF(at.x() - 90, at.y() + 13, 180, 18), Qt::AlignHCenter | Qt::AlignTop, QString::fromStdString(name));
    }
}

void Picture::carry(const Sky &sky) {
    for (Thread &thread : m_threads) {
        const auto link = sky.links().find(thread.cookie);
        const bool flows = link != sky.links().end() && link->second.counted && !link->second.reaching;
        thread.up = flows ? link->second.up : 0;
        thread.down = flows ? link->second.down : 0;
    }
}

Thread Picture::glimpse(const Sky &sky, const Glimpse &seen) const {
    const bool hidden = seen.veiled && throughTor(sky.mode());
    const QPointF far = hidden ? knot() : seen.reach == Reach::Near ? shore(seen.place) : star(seen.place);
    Thread thread = strand(machine(), far, 0);
    thread.tint = !seen.answered ? Pale : seen.inbound ? Rose : seen.seal == Seal::Open ? Amber : Starlight;
    return thread;
}

// ── The beads ───────────────────────────────────────────────────────────────

namespace {

constexpr size_t BeadsAtMost = 360;

// How many beads a second a flow of `rate` bytes a second sends out. A slow
// trickle still shows; a flood does not become a blur.
double beadsFor(double rate) {
    if (rate < 64)
        return 0;
    return std::clamp(0.24 * std::log2(rate / 64), 0.3, 2.4);
}

double radiusOf(float size) { return 2.6 + 0.7 * size; }

// The pixels a bead lies on are kept track of in whole squares of this many
// pixels a side. Hundreds of small overlapping patches make a region that is
// slow to put together and slow to draw through; squares on a grid do not.
constexpr int Square = 16;

void cover(std::vector<uint32_t> *squares, const QPointF &where, qreal scale) {
    const double reach = radiusOf(3) * scale + 1.5, x = where.x() * scale, y = where.y() * scale;
    const int left = int(std::floor((x - reach) / Square)), right = int(std::floor((x + reach) / Square));
    const int top = int(std::floor((y - reach) / Square)), bottom = int(std::floor((y + reach) / Square));
    for (int row = std::max(top, 0); row <= std::min(bottom, 0xffff); ++row)
        for (int column = std::max(left, 0); column <= std::min(right, 0xffff); ++column)
            squares->push_back(uint32_t(row) << 16 | uint32_t(column));
}

// `side`: of a square, in pixels.
QRegion regionOf(std::vector<uint32_t> *squares, int side = Square) {
    std::sort(squares->begin(), squares->end());
    squares->erase(std::unique(squares->begin(), squares->end()), squares->end());
    // Row by row and left to right, neighbours joined: the order a region is kept in.
    QVector<QRect> rects;
    for (size_t i = 0; i < squares->size();) {
        size_t j = i + 1;
        while (j < squares->size() && (*squares)[j] == (*squares)[j - 1] + 1 && (*squares)[j] >> 16 == (*squares)[i] >> 16)
            ++j;
        rects.append(QRect(int((*squares)[i] & 0xffff) * side, int((*squares)[i] >> 16) * side, int(j - i) * side, side));
        i = j;
    }
    QRegion region;
    region.setRects(rects.constData(), int(rects.size()));
    return region;
}

}   // namespace

QPointF Motion::pointAt(const Thread &thread, double at) {
    const qreal want = std::clamp(at, 0.0, 1.0) * thread.along.last();
    const auto next = std::lower_bound(thread.along.begin(), thread.along.end(), want);
    const int i = std::clamp(int(next - thread.along.begin()), 1, int(thread.along.size()) - 1);
    const qreal span = thread.along[i] - thread.along[i - 1];
    const qreal t = span > 0 ? (want - thread.along[i - 1]) / span : 0;
    return thread.points[i - 1] + (thread.points[i] - thread.points[i - 1]) * t;
}

void Motion::follow(const std::vector<Thread> &threads) {
    std::unordered_map<uint64_t, const Flow *> before;
    for (const Flow &flow : m_flows)
        before.emplace(flow.thread.cookie, &flow);
    std::vector<Flow> flows;
    flows.reserve(threads.size());
    std::vector<uint64_t> launched;
    for (const Thread &thread : threads) {
        Flow flow;
        flow.thread = thread;
        const auto old = before.find(thread.cookie);
        if (old != before.end()) {
            flow.upDue = old->second->upDue;
            flow.downDue = old->second->downDue;
        } else {
            m_random = scramble(m_random + uint32_t(thread.cookie));
            flow.upDue = 0.6 * chance(m_random);
            flow.downDue = 0.6 * chance(m_random + 1);
            if (thread.fresh)
                launched.push_back(thread.cookie);
        }
        flows.push_back(std::move(flow));
    }
    m_flows = std::move(flows);

    std::unordered_map<uint64_t, int> index;
    for (size_t i = 0; i < m_flows.size(); ++i)
        index.emplace(m_flows[i].thread.cookie, int(i));
    std::vector<Bead> kept;
    for (Bead &bead : m_beads) {
        if (!bead.loose) {
            const auto old = bead.thread >= 0 && bead.thread < int(m_flowIds.size()) ? index.find(m_flowIds[size_t(bead.thread)]) : index.end();
            if (old == index.end()) {
                m_left.push_back(bead.where);
                continue;
            }
            bead.thread = old->second;
        }
        kept.push_back(bead);
    }
    m_beads = std::move(kept);
    m_flowIds.clear();
    m_flowing = false;
    for (const Flow &flow : m_flows) {
        m_flowIds.push_back(flow.thread.cookie);
        m_flowing |= beadsFor(flow.thread.up) > 0 || beadsFor(flow.thread.down) > 0;
    }

    // A connection just made sends one bright bead up its new thread.
    for (uint64_t cookie : launched) {
        if (m_beads.size() >= BeadsAtMost)
            break;
        const int i = index.at(cookie);
        Bead bead;
        bead.thread = i;
        bead.at = 0;
        bead.speed = std::clamp(340.0 / std::max<qreal>(m_flows[size_t(i)].thread.along.last(), 1), 0.25, 1.6);
        bead.size = 3;
        bead.tint = m_flows[size_t(i)].thread.tint;
        bead.where = pointAt(m_flows[size_t(i)].thread, 0);
        m_beads.push_back(bead);
    }
}

void Motion::glimpse(const Thread &thread, bool answered) {
    if (m_beads.size() >= BeadsAtMost)
        return;
    m_glimpses.push_back(thread);
    Bead bead;
    bead.loose = true;
    bead.thread = int(m_glimpses.size()) - 1;
    bead.speed = std::clamp(340.0 / std::max<qreal>(thread.along.last(), 1), 0.25, 1.6);
    // What was never answered goes out on the way.
    bead.dies = answered ? 2 : 0.45;
    bead.size = 2;
    bead.tint = thread.tint;
    bead.where = pointAt(thread, 0);
    m_beads.push_back(bead);
}

QRegion Motion::advance(double seconds, qreal scale) {
    std::vector<uint32_t> touched;
    m_flowing = false;
    for (size_t i = 0; i < m_flows.size(); ++i) {
        Flow &flow = m_flows[i];
        const double length = std::max<qreal>(flow.thread.along.last(), 1);
        const double speed = std::clamp(250.0 / length, 0.22, 1.4);
        const auto send = [&](double rate, double *due, bool outward) {
            const double often = beadsFor(rate);
            if (often <= 0) {
                *due = std::min(*due, 0.5);
                return;
            }
            m_flowing = true;
            *due -= seconds;
            while (*due <= 0) {
                m_random = scramble(m_random + 0x632be5abU);
                *due += (0.7 + 0.6 * chance(m_random)) / often;
                if (m_beads.size() >= BeadsAtMost)
                    continue;
                Bead bead;
                bead.thread = int(i);
                bead.at = outward ? 0 : 1;
                bead.speed = (outward ? speed : -speed) * (0.9 + 0.2 * chance(m_random + 7));
                bead.size = float(std::clamp(int(std::log10(rate / 64) * 0.9), 0, 3));
                bead.tint = outward ? mixed(flow.thread.tint, Qt::white, 0.45) : flow.thread.tint;
                bead.where = pointAt(flow.thread, bead.at);
                m_beads.push_back(bead);
            }
        };
        send(flow.thread.up, &flow.upDue, true);
        send(flow.thread.down, &flow.downDue, false);
    }

    std::vector<Bead> alive;
    alive.reserve(m_beads.size());
    for (Bead &bead : m_beads) {
        cover(&touched, bead.where, scale);
        bead.at += bead.speed * seconds;
        if (bead.at < 0 || bead.at > 1 || bead.at >= bead.dies)
            continue;
        const Thread &thread = bead.loose ? m_glimpses[size_t(bead.thread)] : m_flows[size_t(bead.thread)].thread;
        bead.where = pointAt(thread, bead.at);
        bead.glow = bead.dies < 1.5 ? 1 - bead.at / bead.dies : 1;
        cover(&touched, bead.where, scale);
        alive.push_back(bead);
    }
    m_beads = std::move(alive);
    // The threads of glimpses are only needed while a bead is on one.
    if (!m_glimpses.empty() && std::none_of(m_beads.begin(), m_beads.end(), [](const Bead &b) { return b.loose; }))
        m_glimpses.clear();
    return regionOf(&touched);
}

void Motion::stop() {
    for (const Bead &bead : m_beads)
        m_left.push_back(bead.where);
    m_beads.clear();
    m_glimpses.clear();
}

QRegion Motion::left(qreal scale) {
    std::vector<uint32_t> touched;
    for (const QPointF &where : m_left)
        cover(&touched, where, scale);
    m_left.clear();
    return regionOf(&touched);
}

QRegion changedSince(const QImage &image, Marks *marks) {
    const QRect all(0, 0, image.width(), image.height());
    const int columns = (image.width() + Square - 1) / Square, rows = (image.height() + Square - 1) / Square;
    std::vector<uint64_t> now(size_t(columns) * size_t(rows), 0);
    for (int y = 0; y < image.height(); ++y) {
        const uchar *line = image.constScanLine(y);
        uint64_t *row = now.data() + size_t(y / Square) * size_t(columns);
        for (int column = 0; column < columns; ++column) {
            const int pixels = std::min(Square, image.width() - column * Square);
            const uchar *from = line + size_t(column) * Square * 4;
            uint64_t mark = row[column];
            // Two pixels at a time, and each where it lies: the same light a pixel further on is a change.
            for (int i = 0; i + 1 < pixels; i += 2, from += 8) {
                uint64_t pair;
                std::memcpy(&pair, from, 8);
                mark = (mark + pair) * 0x9e3779b97f4a7c15ULL;
            }
            if (pixels & 1) {
                uint32_t one;
                std::memcpy(&one, from, 4);
                mark = (mark + one) * 0x9e3779b97f4a7c15ULL;
            }
            row[column] = mark;
        }
    }

    QRegion changed(all);
    if (marks->size == image.size() && marks->squares.size() == now.size()) {
        // Told in tiles of four squares a side. A thread that grew brighter is
        // then a few dozen pieces and not a few hundred, and a compositor that
        // composes in software pays for every piece it is handed.
        constexpr int Tile = 4;
        std::vector<uint32_t> tiles;
        for (int row = 0; row < rows; ++row)
            for (int column = 0; column < columns; ++column)
                if (now[size_t(row) * size_t(columns) + size_t(column)] != marks->squares[size_t(row) * size_t(columns) + size_t(column)])
                    tiles.push_back(uint32_t(row / Tile) << 16 | uint32_t(column / Tile));
        const QRegion pieces = regionOf(&tiles, Square * Tile) & all;
        // Most of it: one piece is less to say, and less to put together.
        const size_t tilesInAll = size_t((columns + Tile - 1) / Tile) * size_t((rows + Tile - 1) / Tile);
        if (tiles.size() * 2 < tilesInAll)
            changed = pieces;
    }
    marks->size = image.size();
    marks->squares = std::move(now);
    return changed;
}

namespace {

// A bead is the same few pixels of light wherever it is, so it is drawn once
// and kept: once for each colour and size, and for each of the sixteen places
// its middle can lie within a pixel, which keeps its movement smooth.
constexpr int Places = 4;

struct Sprite {
    QImage light;       // on black, to be added to the frame
    int margin = 0;     // from its corner to the pixel its middle lies in
};

const Sprite &spriteOf(const QColor &tint, float size, qreal scale, int px, int py) {
    static QHash<quint64, Sprite> kept;
    const quint64 key = quint64(tint.rgb() & 0xffffff) | quint64(int(size)) << 24 | quint64(px) << 26 | quint64(py) << 28
                      | quint64(qRound(scale * 64)) << 30;
    const auto found = kept.constFind(key);
    if (found != kept.constEnd())
        return *found;
    const double radius = radiusOf(size);
    Sprite sprite;
    sprite.margin = int(std::ceil(radius * scale)) + 1;
    const int side = 2 * sprite.margin + 1;
    sprite.light = QImage(side, side, QImage::Format_RGB32);
    sprite.light.fill(Qt::black);
    // Light works in the picture's units; the sprite is in pixels.
    Light light(&sprite.light, 1);
    const QPointF middle(sprite.margin + (px + 0.5) / Places, sprite.margin + (py + 0.5) / Places);
    light.round(middle, radius * scale, radius * scale, mixed(tint, Qt::white, 0.75), tint, 1, Light::Bead);
    if (kept.size() > 4096)
        kept.clear();
    return *kept.insert(key, sprite);
}

}   // namespace

void Motion::paint(QImage *frame, qreal scale) const {
    QRgb *const bits = reinterpret_cast<QRgb *>(frame->bits());
    const size_t stride = size_t(frame->bytesPerLine()) / 4;
    const int width = frame->width(), height = frame->height();
    for (const Bead &bead : m_beads) {
        const double x = bead.where.x() * scale, y = bead.where.y() * scale;
        const int cx = int(std::floor(x)), cy = int(std::floor(y));
        const Sprite &sprite = spriteOf(bead.tint, bead.size, scale, int((x - cx) * Places), int((y - cy) * Places));
        const int strength = std::clamp(int(bead.glow * 256), 0, 256), side = sprite.light.width();
        const int left = cx - sprite.margin, top = cy - sprite.margin;
        for (int row = std::max(0, -top); row < side && top + row < height; ++row) {
            const QRgb *from = reinterpret_cast<const QRgb *>(sprite.light.constScanLine(row));
            QRgb *to = bits + size_t(top + row) * stride;
            for (int column = std::max(0, -left); column < side && left + column < width; ++column) {
                const QRgb add = from[column] & 0xffffff;
                if (!add)
                    continue;
                QRgb &pixel = to[left + column];
                pixel = qRgb(std::min(255, qRed(pixel) + (qRed(add) * strength >> 8)),
                             std::min(255, qGreen(pixel) + (qGreen(add) * strength >> 8)),
                             std::min(255, qBlue(pixel) + (qBlue(add) * strength >> 8)));
            }
        }
    }
}

}   // namespace sky
