#pragma once
#include <windows.h>

namespace hardware_simulator {

// Marks the one programmatic mouse move used to re-seed the viewer cursor
// after pointer lock. The Flutter child-window subclass consumes only moves
// with this tag so Flutter never forwards them to the remote host.
constexpr ULONG_PTR kCursorReseedExtraInfo =
    static_cast<ULONG_PTR>(0x43505052);  // "CPPR"

HDESK syncThreadDesktop();
bool send_input(INPUT& input);

}  // namespace hardware_simulator
