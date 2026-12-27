#ifdef NDEBUG
#undef NDEBUG
#endif

#include <cassert>
#include <climits>
#include <cstdint>
#include <initializer_list>

#include "../input/window_mouse_sender.h"

namespace {
int width = 4480, height = 1440;
constexpr POINT origin{-1920, -360};
RECT clip{-1920, -360, 2560, 1080};
bool swapped = false, on_monitor = true, can_clip = true;
UINT calls = 0, accepted = 2, count = 0;
INPUT batch[2]{};

int WINAPI Metric(int index) {
  switch (index) {
    case SM_XVIRTUALSCREEN:
      return origin.x;
    case SM_YVIRTUALSCREEN:
      return origin.y;
    case SM_CXVIRTUALSCREEN:
      return width;
    case SM_CYVIRTUALSCREEN:
      return height;
    case SM_SWAPBUTTON:
      return swapped;
    default:
      assert(false);
      return 0;
  }
}

HMONITOR WINAPI Monitor(POINT, DWORD flags) {
  assert(flags == MONITOR_DEFAULTTONULL);
  return on_monitor ? reinterpret_cast<HMONITOR>(1) : nullptr;
}

BOOL WINAPI Clip(RECT* bounds) {
  *bounds = clip;
  return can_clip;
}

UINT WINAPI Record(UINT length, INPUT* events, int size) {
  assert(size == sizeof(INPUT) && (length == 1 || length == 2));
  ++calls;
  count = length;
  for (UINT i = 0; i < length; ++i) {
    assert(events[i].type == INPUT_MOUSE);
    batch[i] = events[i];
  }
  return accepted < length ? accepted : length;
}

const hardware_simulator::WindowMouseSender mouse{Metric, Monitor, Clip,
                                                  Record};

void CheckPosition(POINT p) {
  const auto& move = batch[0].mi;
  assert(move.dwFlags ==
         (MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK));
  assert(move.dx >= 0 && move.dx <= 65535 && move.dy >= 0 && move.dy <= 65535);
  assert(int64_t{move.dx} * width / 65536 + origin.x == p.x);
  assert(int64_t{move.dy} * height / 65536 + origin.y == p.y);
}

void CheckMapping() {
  assert(mouse.Send(origin, WM_MOUSEMOVE, 0));
  assert(batch[0].mi.dx == 7 && batch[0].mi.dy == 23);
  for (POINT point : {origin, POINT{-1, -1}, POINT{0, 0}, POINT{2559, 1079}}) {
    assert(mouse.Send(point, WM_MOUSEMOVE, 0) && count == 1);
    CheckPosition(point);
  }
  const auto before = calls;
  for (POINT point : {POINT{-1921, 0}, POINT{2560, 0}, POINT{0, -361},
                      POINT{0, 1080}, POINT{LONG_MAX, LONG_MIN}})
    assert(!mouse.Send(point, WM_LBUTTONDOWN, 0));
  on_monitor = false;
  assert(!mouse.Send({0, 0}, WM_LBUTTONDOWN, 0));
  on_monitor = true;
  can_clip = false;
  assert(!mouse.Send({0, 0}, WM_LBUTTONDOWN, 0));
  can_clip = true;
  clip.left = 1;
  assert(!mouse.Send({0, 0}, WM_LBUTTONDOWN, 0));
  width = 0;
  assert(!mouse.Send({1, 0}, WM_LBUTTONDOWN, 0));
  assert(calls == before);

  clip = {origin.x, origin.y, LONG_MAX, LONG_MAX};
  for (int extent : {1, 1920, 49153, 65535, 65536}) {
    width = extent;
    for (int x = 0; x < width; ++x) {
      POINT point{origin.x + x, origin.y};
      assert(mouse.Send(point, WM_MOUSEMOVE, 0));
      CheckPosition(point);
    }
  }
  width = 131072;  // Only even offsets can be encoded.
  assert(mouse.Send(origin, WM_MOUSEMOVE, 0));
  assert(!mouse.Send({origin.x + 1, origin.y}, WM_LBUTTONDOWN, 0));
  width = 4480;
}

void CheckButtons() {
  struct Button {
    UINT down, dbl, up;
    DWORD press, release;
  };
  for (const Button button :
       {Button{WM_LBUTTONDOWN, WM_LBUTTONDBLCLK, WM_LBUTTONUP,
               MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP},
        Button{WM_RBUTTONDOWN, WM_RBUTTONDBLCLK, WM_RBUTTONUP,
               MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP},
        Button{WM_MBUTTONDOWN, WM_MBUTTONDBLCLK, WM_MBUTTONUP,
               MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP}}) {
    for (const UINT kind : {button.down, button.dbl, button.up}) {
      const auto before = calls;
      assert(mouse.Send(origin, kind, 0) && count == 2 && calls == before + 1);
      CheckPosition(origin);
      assert(batch[1].mi.dwFlags ==
             (kind == button.up ? button.release : button.press));
    }
    assert(mouse.Release(button.up) && count == 1);
    assert(batch[0].mi.dwFlags == button.release);
  }
  swapped = true;
  assert(mouse.Send(origin, WM_LBUTTONDOWN, 0));
  assert(batch[1].mi.dwFlags == MOUSEEVENTF_RIGHTDOWN);
  assert(mouse.Send(origin, WM_RBUTTONDBLCLK, 0));
  assert(batch[1].mi.dwFlags == MOUSEEVENTF_LEFTDOWN);
  on_monitor = can_clip = false;
  assert(mouse.Release(WM_LBUTTONUP) && count == 1);
  assert(batch[0].mi.dwFlags == MOUSEEVENTF_RIGHTUP);
  assert(batch[0].mi.dx == 0 && batch[0].mi.dy == 0);
  on_monitor = can_clip = true;
  swapped = false;
}

void CheckFailure() {
  const auto before = calls;
  for (UINT kind : {WM_MOUSEMOVE, WM_LBUTTONDOWN, WM_MBUTTONDBLCLK,
                    WM_MOUSEWHEEL, WM_XBUTTONUP})
    assert(!mouse.Release(kind));
  assert(!mouse.Send(origin, WM_KEYDOWN, 0));
  assert(!mouse.Send(origin, WM_XBUTTONDOWN, 0));
  assert(!mouse.Send(origin, WM_MOUSEMOVE, 10));
  assert(!mouse.Send(origin, WM_MOUSEWHEEL, 0));
  assert(!mouse.Send(origin, WM_MOUSEWHEEL, INT_MAX));
  assert(calls == before);
  accepted = 1;  // Only the movement was inserted. No replay.
  assert(!mouse.Send(origin, WM_LBUTTONDOWN, 0) && calls == before + 1);
  assert(!mouse.Send(origin, WM_LBUTTONUP, 0) && calls == before + 2);
  assert(!mouse.Send(origin, WM_MOUSEWHEEL, 120) && calls == before + 3);
  accepted = 0;
  assert(!mouse.Send(origin, WM_MOUSEMOVE, 0) && calls == before + 4);
  assert(!mouse.Release(WM_LBUTTONUP) && calls == before + 5);
}
}  // namespace

int main() {
  // 没有服务时，恢复请求不能自行模拟额外的鼠标事件。
  assert(!hardware_simulator::ReleaseWindowDrag(nullptr, 0));
  assert(!hardware_simulator::ReleaseWindowDrag(reinterpret_cast<HWND>(1), 42));
  hardware_simulator::WindowTarget checked{};
  checked.verify_client = true;
  assert(!mouse.Send(origin, WM_LBUTTONDOWN, 0, checked));
  assert(calls == 0);
  assert(!hardware_simulator::RequestWindowUncover({}, origin).has_value());
  CheckMapping();
  CheckButtons();
  for (int delta : {-120, 1, 240}) {
    assert(mouse.Send(origin, WM_MOUSEWHEEL, delta) && count == 2);
    CheckPosition(origin);
    assert(batch[1].mi.dwFlags == MOUSEEVENTF_WHEEL);
    assert(batch[1].mi.mouseData == static_cast<DWORD>(delta));
  }
  CheckFailure();
}
