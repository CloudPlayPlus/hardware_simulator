#include "../include/hardware_simulator/window_mouse.h"

#include <climits>
#include <cstdint>

#include "window_mouse_sender.h"
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
#include "../service/desktop_service_input_client.h"
#include "ipc_protocol.h"
#endif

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

bool WindowMouseSender::Submit(WindowTarget target, INPUT* batch, UINT count) const {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  desktop_ipc::WindowInput request{};
  request.created = GetTickCount64();
  request.root = reinterpret_cast<uintptr_t>(target.root);
  request.recipient = reinterpret_cast<uintptr_t>(target.recipient);
  request.pid = target.pid;
  request.foreground = reinterpret_cast<uintptr_t>(target.foreground);
  request.capture = reinterpret_cast<uintptr_t>(target.capture);
  if (batch->type == INPUT_KEYBOARD) {
    request.vk = batch->ki.wVk;
    request.flags = batch->ki.dwFlags;
  } else {
    request.flags = batch->mi.dwFlags | batch[count - 1].mi.dwFlags;
    request.x = batch->mi.dx;
    request.y = batch->mi.dy;
    request.data = static_cast<int32_t>(batch[count - 1].mi.mouseData);
  }
  if (auto result = DesktopServiceInputClient::Instance().SendWindowRequest(request))
    return *result;
#else
  (void)target;
#endif
  return send(count, batch, sizeof(INPUT)) == count;
}

bool WindowMouseSender::Send(POINT screen, UINT kind, int delta, WindowTarget target) const {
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
  return Submit(target, batch, count);
}

bool WindowMouseSender::Release(UINT up_kind) const {
  if (up_kind != WM_LBUTTONUP && up_kind != WM_RBUTTONUP &&
      up_kind != WM_MBUTTONUP)
    return false;
  INPUT up{};
  up.type = INPUT_MOUSE;
  up.mi.dwFlags = ButtonFlag(up_kind, metric(SM_SWAPBUTTON) != 0);
  return Submit({}, &up, 1);
}

bool ProbeSecureWindow(DWORD& prompt, DWORD& display) {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  return DesktopServiceInputClient::Instance().ProbeSecureWindow(prompt, display);
#else
  (void)prompt;
  (void)display;
  return false;
#endif
}

bool SendSecureInput(DWORD prompt, DWORD display, const INPUT& input) {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  desktop_ipc::WindowInput request{};
  request.root = prompt;
  request.recipient = display;
  request.created = GetTickCount64();
  if (input.type == INPUT_KEYBOARD) {
    request.vk = input.ki.wVk;
    request.flags = input.ki.dwFlags;
  } else {
    request.flags = input.mi.dwFlags;
    request.x = input.mi.dx;
    request.y = input.mi.dy;
    request.data = static_cast<int32_t>(input.mi.mouseData);
  }
  return DesktopServiceInputClient::Instance().SendWindowRequest(request, true).value_or(false);
#else
  (void)prompt;
  (void)display;
  (void)input;
  return false;
#endif
}

std::optional<bool> SendWindowMoves(WindowTarget target, const POINT* moves, size_t count) {
  constexpr size_t limit = 16;
  if (!moves || !count || count > limit || !target.root || !target.recipient ||
      target.root != target.foreground || !target.pid) return false;
  for (size_t i = 0; i < count; ++i) {
    const auto& p = moves[i];
    if ((!p.x && !p.y) || p.x < -32767 || p.x > 32767 || p.y < -32767 || p.y > 32767)
      return false;
  }
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  static_assert(limit == desktop_ipc::kMaxWindowMoves);
  desktop_ipc::WindowInput requests[limit]{};
  const auto now = GetTickCount64();
  for (size_t i = 0; i < count; ++i) {
    auto& w = requests[i];
    w.created = now;
    w.root = w.foreground = reinterpret_cast<uintptr_t>(target.root);
    w.recipient = reinterpret_cast<uintptr_t>(target.recipient);
    w.pid = target.pid;
    w.capture = reinterpret_cast<uintptr_t>(target.capture);
    w.flags = MOUSEEVENTF_MOVE;
    w.x = moves[i].x;
    w.y = moves[i].y;
  }
  if (auto result = DesktopServiceInputClient::Instance().SendWindowBatch(requests, count))
    return *result;
#endif
  // 未选择服务。调用者沿用本地逐条复核路径，不能重放已提交的批次。
  return std::nullopt;
}

bool SendWindowInput(WindowTarget target, const INPUT& input) {
  INPUT copy = input;
  return kDesktop.Submit(target, &copy, 1);
}

bool SendWindowMouse(WindowTarget target, POINT screen, UINT kind, int delta) {
  return kDesktop.Send(screen, kind, delta, target);
}

std::optional<bool> RequestWindowUncover(WindowTarget target, POINT screen) {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (!target.root || !target.pid || !target.foreground || !target.recipient ||
      target.capture) return false;
  desktop_ipc::WindowInput request{};
  request.created = GetTickCount64();
  request.root = reinterpret_cast<uintptr_t>(target.root);
  request.pid = target.pid;
  request.foreground = reinterpret_cast<uintptr_t>(target.foreground);
  request.recipient = reinterpret_cast<uintptr_t>(target.recipient);
  request.flags = desktop_ipc::kUncoverWindow;
  request.x = screen.x;
  request.y = screen.y;
  return DesktopServiceInputClient::Instance().SendWindowRequest(request);
#else
  (void)target;
  (void)screen;
  return std::nullopt;
#endif
}

std::optional<bool> RequestWindowState(HWND root, DWORD pid, HWND owner,
                                       int show, int width, int height) {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (!root || !pid) return false;
  desktop_ipc::WindowInput request{};
  request.created = GetTickCount64();
  request.root = reinterpret_cast<uintptr_t>(root);
  request.pid = pid;
  request.recipient = reinterpret_cast<uintptr_t>(owner);
  request.flags = desktop_ipc::kWindowState;
  request.data = show;
  request.x = width;
  request.y = height;
  return DesktopServiceInputClient::Instance().SendWindowRequest(request);
#else
  (void)root;
  (void)pid;
  (void)owner;
  (void)show;
  (void)width;
  (void)height;
  return std::nullopt;
#endif
}

bool ReleaseWindowDrag(HWND root, DWORD pid) {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (!root || !pid) return false;
  desktop_ipc::WindowInput request{};
  request.created = GetTickCount64();
  request.root = reinterpret_cast<uintptr_t>(root);
  request.pid = pid;
  request.flags = desktop_ipc::kRestoreWindowDrag |
                  ButtonFlag(WM_LBUTTONUP, GetSystemMetrics(SM_SWAPBUTTON) != 0);
  return DesktopServiceInputClient::Instance().SendWindowRequest(request).value_or(false);
#else
  (void)root;
  (void)pid;
  return false;
#endif
}

bool ReleaseWindowMouse(UINT up_kind) { return kDesktop.Release(up_kind); }

}  // namespace hardware_simulator
