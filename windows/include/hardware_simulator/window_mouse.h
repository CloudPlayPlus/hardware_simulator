#pragma once

#include <windows.h>

namespace hardware_simulator {

#ifdef FLUTTER_PLUGIN_IMPL
#define WINDOW_MOUSE_API __declspec(dllexport)
#else
#define WINDOW_MOUSE_API
#endif

// The caller must authorize the target and its capture before each call.
// screen is a physical pixel on the virtual desktop. Button messages are
// logical (WM_LBUTTONDOWN means primary, including swapped-button setups).
// A double click supplies only the second press. delta is a signed wheel
// delta for WM_MOUSEWHEEL and zero for all other messages.
// A false result can mean only the move was inserted. Never replay a batch.
WINDOW_MOUSE_API bool SendWindowMouse(POINT screen, UINT kind, int delta);

// Cancel a held logical button without moving. Accepts only L/R/MBUTTONUP.
WINDOW_MOUSE_API bool ReleaseWindowMouse(UINT up_kind);

#undef WINDOW_MOUSE_API

}  // namespace hardware_simulator
