#include "../include/hardware_simulator/window_mouse.h"

#include <climits>
#include <cstdint>

#include "window_mouse_sender.h"

namespace hardware_simulator {
namespace {
const WindowMouseSender kDesktop{GetSystemMetrics, MonitorFromPoint,
                                 GetClipCursor, SendInput};

// Windows maps code to floor(code * extent / 65536). Pick the pixel
// centre, then require an exact inverse even on very wide virtual desktops.
bool AbsolutePixel(LONG pixel, int origin, int extent, LONG& result) {
  const int64_t offset = static_cast<int64_t>(pixel) - origin;
  if (extent <= 0 || offset < 0 || offset >= extent) return false;
  constexpr int64_t range = 65536;
  const auto centre = offset * range + range / 2;
  // Nearest code, rounding ties down so a one-code pixel maps to itself.
  const auto code = (centre + (extent - 1) / 2) / extent;
  if (code >= range || code * extent / range != offset) return false;
  result = static_cast<LONG>(code);
  return true;
}

DWORD ButtonFlag(UINT kind, bool swapped) {
  switch (kind) {
    case WM_LBUTTONDOWN:
    case WM_LBUTTONDBLCLK:
      return swapped ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_LEFTDOWN;
    case WM_RBUTTONDOWN:
    case WM_RBUTTONDBLCLK:
      return swapped ? MOUSEEVENTF_LEFTDOWN : MOUSEEVENTF_RIGHTDOWN;
    case WM_MBUTTONDOWN:
    case WM_MBUTTONDBLCLK:
      return MOUSEEVENTF_MIDDLEDOWN;
    case WM_LBUTTONUP:
      return swapped ? MOUSEEVENTF_RIGHTUP : MOUSEEVENTF_LEFTUP;
    case WM_RBUTTONUP:
      return swapped ? MOUSEEVENTF_LEFTUP : MOUSEEVENTF_RIGHTUP;
    case WM_MBUTTONUP:
      return MOUSEEVENTF_MIDDLEUP;
    default:
      return 0;
  }
}
}  // namespace

bool WindowMouseSender::Send(POINT screen, UINT kind, int delta) const {
  INPUT batch[2]{};
  batch[0].type = INPUT_MOUSE;
  auto& move = batch[0].mi;
  move.dwFlags =
      MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
  if (!AbsolutePixel(screen.x, metric(SM_XVIRTUALSCREEN),
                     metric(SM_CXVIRTUALSCREEN), move.dx) ||
      !AbsolutePixel(screen.y, metric(SM_YVIRTUALSCREEN),
                     metric(SM_CYVIRTUALSCREEN), move.dy))
    return false;

  const UINT count = kind == WM_MOUSEMOVE ? 1 : 2;
  batch[1].type = INPUT_MOUSE;
  auto& action = batch[1].mi;
  if (kind == WM_MOUSEWHEEL) {
    if (!delta || delta < SHRT_MIN || delta > SHRT_MAX) return false;
    action.dwFlags = MOUSEEVENTF_WHEEL;
    action.mouseData = static_cast<DWORD>(delta);
  } else if (delta) {
    return false;
  } else if (kind != WM_MOUSEMOVE) {
    action.dwFlags = ButtonFlag(kind, metric(SM_SWAPBUTTON) != 0);
    if (!action.dwFlags) return false;
  }

  // Never let Windows clamp a click into a monitor gap or a different window.
  RECT bounds{};
  if (!monitor(screen, MONITOR_DEFAULTTONULL) || !clip(&bounds) ||
      !PtInRect(&bounds, screen))
    return false;
  return send(count, batch, sizeof(INPUT)) == count;
}

bool WindowMouseSender::Release(UINT up_kind) const {
  if (up_kind != WM_LBUTTONUP && up_kind != WM_RBUTTONUP &&
      up_kind != WM_MBUTTONUP)
    return false;
  INPUT up{};
  up.type = INPUT_MOUSE;
  up.mi.dwFlags = ButtonFlag(up_kind, metric(SM_SWAPBUTTON) != 0);
  return send(1, &up, sizeof(INPUT)) == 1;
}

bool SendWindowMouse(POINT screen, UINT kind, int delta) {
  return kDesktop.Send(screen, kind, delta);
}

bool ReleaseWindowMouse(UINT up_kind) { return kDesktop.Release(up_kind); }

}  // namespace hardware_simulator
