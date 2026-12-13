// When the beads rest.
//
// The beads are the one part of the picture that asks something of the
// compositor thirty times a second. With a graphics card that is next to
// nothing. Where the compositor composes in software (a virtual machine
// without 3D, a machine whose driver failed), or is already hard at work for
// something else, every frame is paid for by the processor, and a background
// is the last thing that should be adding to it.
//
// So while the beads move, what the compositor spends is watched. Over the
// budget for two samples running, the beads rest: for half a minute at first,
// and twice as long each time they are tried again and it is no better. The
// still part of the picture carries on, at once a second at the most.
#pragma once

#include <algorithm>

namespace sky {

class Thrift {
public:
    static constexpr double Budget = 0.15;          // of one processor, for the compositor while the beads move
    static constexpr double Every = 2;              // seconds between two samples
    static constexpr int Patience = 2;              // samples over the budget in a row before the beads rest
    static constexpr double FirstRest = 30;         // seconds
    static constexpr double LongestRest = 900;
    static constexpr int Settled = 15;              // samples within the budget in a row: the trouble has passed

    // What the compositor spent since the sample before, as a share of one
    // processor, with the beads moving all that while.
    void spent(double now, double share) {
        if (share <= Budget) {
            m_over = 0;
            if (++m_within >= Settled)
                m_rest = FirstRest;
            return;
        }
        m_within = 0;
        if (++m_over < Patience)
            return;
        m_over = 0;
        m_until = now + m_rest;
        m_rest = std::min(m_rest * 2, LongestRest);
    }

    // The beads start to move: what was counted the last time they did is forgotten.
    void begin() { m_over = 0; }

    bool resting(double now) const { return now < m_until; }

private:
    int m_over = 0;
    int m_within = 0;
    double m_rest = FirstRest;
    double m_until = -1;
};

}   // namespace sky
