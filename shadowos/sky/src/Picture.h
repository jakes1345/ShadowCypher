// How the sky is drawn.
//
// The picture is a night over still water. The light at the bottom is this
// machine, the lanterns beside it are the programs that hold connections, the
// stars are the places they are connected to, and the lights along the far
// shore are the machines of the local network. A thread runs from a lantern
// to each place its program is connected to.
//
// It is drawn in two parts so that a quiet machine costs nothing. The still
// part is everything that only changes when a connection does, and is drawn
// again at most once a second. The moving part is the beads that run along a
// thread while it carries something: each is a few pixels, and only those
// pixels are touched from one frame to the next.
#pragma once

#include "Sky.h"

#include <QColor>
#include <QImage>
#include <QPointF>
#include <QRegion>
#include <QSize>
#include <QVector>
#include <cstdint>
#include <vector>


namespace sky {

QColor accentOf(Mode mode);

// A thread as it lies in the picture, for the beads to follow.
struct Thread {
    uint64_t cookie = 0;
    QVector<QPointF> points;    // in the picture's own units, not in pixels of the screen
    QVector<qreal> along;       // how far each point is from the first
    QColor tint;
    double up = 0;              // bytes a second towards the far end
    double down = 0;
    bool fresh = false;
};

class Picture {
public:
    // size is in the picture's own units; one of them is `scale` pixels of the screen.
    void resize(QSize size, qreal scale);
    QSize size() const { return m_size; }
    qreal scale() const { return m_scale; }
    QSize pixels() const { return QSize(qRound(m_size.width() * m_scale), qRound(m_size.height() * m_scale)); }

    // The still part, into an image of pixels() by pixels().
    void still(QImage *image, const Sky &sky, bool labels);
    // The threads as they were last drawn, with what each carries now: the
    // still part does not change with that, only how many beads run.
    void carry(const Sky &sky);

    const std::vector<Thread> &threads() const { return m_threads; }
    // Where a glimpse starts from and where it heads.
    Thread glimpse(const Sky &sky, const Glimpse &glimpse) const;

private:
    QPointF star(const Place &place) const;
    QPointF shore(const Place &place) const;
    QPointF machine() const;
    QPointF knot() const;
    const QImage &backdrop(Mode mode);

    QSize m_size;
    qreal m_scale = 1;
    QImage m_backdrop;
    Mode m_backdropMode = Mode::Normal;
    std::vector<Thread> m_threads;
};

// What is remembered of a picture, to tell which parts of the next one differ:
// a number for each square of it, and no second copy of the picture.
struct Marks {
    QSize size;
    std::vector<uint64_t> squares;
};

// The pixels of `image` that differ from the picture `marks` remembers, in
// whole squares: all of it when that was of another size, or there was none.
// Afterwards `marks` remembers this one. The compositor is told only these, so
// that a star growing brighter does not have it compose the whole screen.
QRegion changedSince(const QImage &image, Marks *marks);

// The beads.
class Motion {
public:
    // The threads have been drawn again: keep the beads whose thread is still there.
    void follow(const std::vector<Thread> &threads);
    // A connection that came and went: one bead along a thread that is not drawn.
    void glimpse(const Thread &thread, bool answered);

    // Move on by `seconds`. Returns the pixels that have to be drawn again.
    QRegion advance(double seconds, qreal scale);
    // Take the beads away. The threads stay, and send new ones when moved on again.
    void stop();
    // The pixels of beads that were taken away where they were: with their
    // thread, or stopped. They are to be drawn again without them.
    QRegion left(qreal scale);
    // Add the beads to a frame that holds the still part.
    void paint(QImage *frame, qreal scale) const;

    bool moving() const { return !m_beads.empty() || m_flowing; }

private:
    struct Bead {
        int thread = -1;        // index into m_threads, or into m_glimpses when loose
        bool loose = false;
        double at = 0;          // 0 at the near end .. 1 at the far end
        double speed = 0;       // of the whole thread a second; negative runs back
        double dies = 2;        // where along the thread it goes out
        float size = 1;
        QColor tint;
        QPointF where;
        qreal glow = 1;
    };
    struct Flow {
        Thread thread;
        double upDue = 0;       // seconds until the next bead
        double downDue = 0;
    };

    static QPointF pointAt(const Thread &thread, double at);

    std::vector<Flow> m_flows;
    std::vector<uint64_t> m_flowIds;     // the cookie of each flow, as the beads last knew them
    std::vector<Thread> m_glimpses;
    std::vector<Bead> m_beads;
    std::vector<QPointF> m_left;         // where beads were when they were taken away
    bool m_flowing = false;
    uint32_t m_random = 0x9e3779b9;
};

}   // namespace sky
