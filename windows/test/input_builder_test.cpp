#include "../input/keyboard_injector.h"
#include "../input/mouse_injector.h"
#include "../input/mouse_move_timing.h"
#include "../input/input_dispatcher.h"
#include "../capture/SmartKeyboardBlocker.h"
#include "../input/touch_pen_controller.h"
#include "../service/desktop_service_input_client.h"
#include "../cursor/cursor_monitor.h"
#include <cstdlib>
#include <string>

#define CHECK(expr) do { if (!(expr)) std::abort(); } while (0)

// Link the real builders against a recorder, never SendInput.
HWND SmartKeyboardBlocker::target_window_ = nullptr;
void CursorMonitor::syncNow() {}
namespace hardware_simulator {
std::vector<std::vector<POINTER_TYPE_INFO>> frames;
std::vector<POINTER_TYPE_INFO> pen;
DesktopServiceInputClient::DesktopServiceInputClient() = default;
DesktopServiceInputClient::~DesktopServiceInputClient() = default;
DesktopServiceInputClient& DesktopServiceInputClient::Instance() {
  static DesktopServiceInputClient recorder;
  return recorder;
}
bool DesktopServiceInputClient::SendTouchInput(const POINTER_TYPE_INFO* data, uint32_t count) {
  frames.emplace_back(data, data + count);
  return true;
}
bool DesktopServiceInputClient::SendPenInput(const POINTER_TYPE_INFO& data) {
  pen.push_back(data);
  return true;
}

std::vector<INPUT> events;
DispatchResult send_input(INPUT& input, MouseMoveTiming*) {
  events.push_back(input);
  return DispatchResult::queued;
}
}

int main() {
  using namespace hardware_simulator;
  for (int vk : {VK_LWIN, VK_RWIN, VK_PAUSE}) {
    const auto down = BuildKeyInput(static_cast<WORD>(vk), true);
    CHECK(down.type == INPUT_KEYBOARD && down.ki.wVk == vk);
    CHECK(down.ki.wScan == 0 && down.ki.dwFlags == 0);
    CHECK(BuildKeyInput(static_cast<WORD>(vk), false).ki.dwFlags == KEYEVENTF_KEYUP);
  }
  for (int vk : {VK_RCONTROL, VK_LEFT, VK_UP, VK_DOWN, VK_RIGHT}) {
    const auto up = BuildKeyInput(static_cast<WORD>(vk), false);
    CHECK(up.ki.wVk == 0 && up.ki.wScan == MapVirtualKey(vk, MAPVK_VK_TO_VSC));
    CHECK(up.ki.dwFlags == (KEYEVENTF_EXTENDEDKEY | KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP));
  }
  PublishMonitors({{{-1920, 0, 0, 1080}, false, 3}, {{0, 0, 1920, 1080}, true, 5}});
  performMouseMoveAbsl(0, 0, 4, false);
  CHECK(events.empty());
  performMouseMoveAbsl(1, 1, 3, false);
  performMouseButton(1, false);
  performMouseMoveAbsl(0, 0, 5, false);
  performMouseButton(1, true);
  CHECK(events.size() == 4);
  CHECK(events[0].mi.dwFlags == (MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK | MOUSEEVENTF_MOVE));
  CHECK(events[1].mi.dwFlags == MOUSEEVENTF_LEFTDOWN);
  CHECK(events[3].mi.dwFlags == MOUSEEVENTF_LEFTUP);
  MouseMoveTiming unmapped;
  performMouseMoveAbsl(0, 0, 4, true, &unmapped);
  CHECK(events.size() == 4 && std::string(unmapped.route) == "unmapped");
  CHECK(unmapped.attempts == 0 && unmapped.service_us == 0);
  MouseMoveTiming mapped;
  performMouseMoveAbsl(1, 1, 3, true, &mapped);
  CHECK(events.size() == 5 && std::string(mapped.route) == "queued");
  CHECK(events.back().mi.dx == events[0].mi.dx &&
        events.back().mi.dy == events[0].mi.dy);
  events.pop_back();
  CHECK(BuildMouseButton(4, true).mi.mouseData == XBUTTON1);
  performMouseScroll(1, 2);
  CHECK(events.size() == 6 && events[4].mi.mouseData == 1);
  CHECK(events[5].mi.mouseData == static_cast<DWORD>(-2));
  HWND window = CreateWindowExW(0, L"STATIC", nullptr, WS_POPUP, 0, 0, 80, 60,
                                nullptr, nullptr, nullptr, nullptr);
  CHECK(window);
  performMouseMoveToWindowPosition(0.5, 0.5, window, kCursorReseedExtraInfo);
  CHECK(events.size() == 7 && events.back().mi.dwExtraInfo == kCursorReseedExtraInfo);
  DestroyWindow(window);

  std::recursive_mutex mutex;
  RepeatState state;
  TouchPenController pointers(mutex, state);
  pointers.performTouchEvent(3, 0, 0, 0, true);
  pointers.performTouchEvent(5, 1, 1, 7, true);
  CHECK(frames.size() == 2 && frames[0].size() == 1 && frames[1].size() == 2);
  CHECK(frames[1][0].touchInfo.pointerInfo.pointerFlags & POINTER_FLAG_UPDATE);
  CHECK(frames[1][1].touchInfo.pointerInfo.pointerFlags & POINTER_FLAG_DOWN);
  pointers.performTouchEvent(3, 0, 0, 0, false);
  CHECK(frames.back()[0].touchInfo.pointerInfo.pointerFlags == POINTER_FLAG_UP);
  pointers.performTouchMove(5, 0.5, 0.5, 7);
  CHECK(frames.back().size() == 1 && frames.back()[0].touchInfo.pointerInfo.pointerId == 7);
  pointers.performTouchEvent(5, 0, 0, 7, false);
  CHECK(state.touches.empty());
  pointers.performPenHover(5, 0, 0);
  const auto now = RepeatState::Clock::now();
  pointers.RefreshPen(now + std::chrono::milliseconds(250));
  CHECK(pen.size() == 2 && !pointers.ClearPen());
  CHECK(!(pen.back().penInfo.pointerInfo.pointerFlags & POINTER_FLAG_INRANGE));
  pointers.performPenEvent(5, 0, 0, true, false, 0.5, 0, 0);
  CHECK(pointers.ClearPen() && !pointers.ClearPen());
  CHECK(pen.back().penInfo.pointerInfo.pointerFlags & POINTER_FLAG_UP);
}
