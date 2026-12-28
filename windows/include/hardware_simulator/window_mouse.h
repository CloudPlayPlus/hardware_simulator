#pragma once

#include <windows.h>
#include <optional>

namespace hardware_simulator {

#ifdef FLUTTER_PLUGIN_IMPL
#define WINDOW_MOUSE_API __declspec(dllexport)
#else
#define WINDOW_MOUSE_API
#endif

// 由 Host 在完成焦点或命中校验时记录。清理松键不需要已销毁的窗口。
struct WindowTarget {
  HWND root = nullptr;
  HWND recipient = nullptr;
  DWORD pid = 0;
  HWND foreground = nullptr;
  HWND capture = nullptr;
};

WINDOW_MOUSE_API bool ProbeSecureWindow(DWORD& prompt, DWORD& display);
WINDOW_MOUSE_API bool SendSecureInput(DWORD prompt, DWORD display, const INPUT& input);
// 从窗口工作线程调用。连续相对移动逐次注入，任何失败都禁止重放。
WINDOW_MOUSE_API std::optional<bool> SendWindowMoves(WindowTarget target, const POINT* moves, size_t count);
WINDOW_MOUSE_API bool SendWindowInput(WindowTarget target, const INPUT& input);

// The caller must authorize the target and its capture before each call.
// screen is a physical pixel on the virtual desktop. Button messages are
// logical (WM_LBUTTONDOWN means primary, including swapped-button setups).
// A double click supplies only the second press. delta is a signed wheel
// delta for WM_MOUSEWHEEL and zero for all other messages.
// A false result can mean only the move was inserted. Never replay a batch.
WINDOW_MOUSE_API bool SendWindowMouse(WindowTarget target, POINT screen, UINT kind, int delta);

// recipient 指向原遮挡控件。仅未选用服务时返回 nullopt。
WINDOW_MOUSE_API std::optional<bool> RequestWindowUncover(WindowTarget target, POINT screen);

// 仅未启用服务时返回 nullopt。show 为零表示只调整外框大小。
WINDOW_MOUSE_API std::optional<bool> RequestWindowState(
    HWND root, DWORD pid, HWND owner, int show, int width = 0, int height = 0);

// Cancel a held logical button without moving. Accepts only L/R/MBUTTONUP.
WINDOW_MOUSE_API bool ReleaseWindowMouse(UINT up_kind);

// 仅请求服务释放本次拖动并尝试复位。返回 true 表示已松键。
WINDOW_MOUSE_API bool ReleaseWindowDrag(HWND root, DWORD pid);

#undef WINDOW_MOUSE_API

}  // namespace hardware_simulator
