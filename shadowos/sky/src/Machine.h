// What the machine says about how hard it is working and what it runs on:
// the two things that decide whether the beads move.
#pragma once

#include <sys/types.h>

namespace sky {

// The processor time a process has used so far, in seconds: its own, not its
// children's. Negative when the kernel will not say.
double processorTime(pid_t pid);

// Whether the machine is running down a battery of its own. The battery of a
// mouse or a headset is not the machine's. `supplies` is where the kernel
// lists what power there is.
bool onBattery(const char *supplies = "/sys/class/power_supply");

}   // namespace sky
