#pragma once
#include <windows.h>
#include "dispatch_policy.h"

namespace hardware_simulator {

// Marks the one programmatic mouse move used to re-seed the viewer cursor
// after pointer lock. The Flutter child-window subclass consumes only moves
// with this tag so Flutter never forwards them to the remote host.
constexpr ULONG_PTR kCursorReseedExtraInfo =
    static_cast<ULONG_PTR>(0x43505052);  // "CPPR"

struct MouseMoveTiming;
DispatchResult DispatchDesktopInput(INPUT input, MouseMoveTiming* timing = nullptr);
DispatchResult send_input(INPUT& input, MouseMoveTiming* timing = nullptr);

}  // namespace hardware_simulator
