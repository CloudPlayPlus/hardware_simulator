#pragma once
#include <algorithm>
#include <cmath>
#include <map>

#include "../display/linux_display.h"

// About 100 conventional wheel notches at 120 units per notch.
constexpr double kMaxLinuxWheelDistance = 12000.0;
inline int logical_scroll_to_linux_wheel(double delta, bool invert) {
  if (!std::isfinite(delta)) {
    return 0;
  }
  const double direction = invert ? -1.0 : 1.0;
  const double native_distance =
      (std::clamp)(delta * direction, -kMaxLinuxWheelDistance,
                   kMaxLinuxWheelDistance);
  return static_cast<int>(std::lround(native_distance));
}

// inputtino uses separate relative and absolute devices. Release each
// button on the device that received its down, even after a mode change.
template <class Mouse>
class LinuxMouseState {
 public:
  using Button = typename Mouse::MOUSE_BUTTON;

  void relative(Mouse& mouse, int x, int y) {
    mouse.move(x, y);
    absolute_ = false;
  }

  void absolute(Mouse& mouse, MonitorBounds point) {
    mouse.move_abs(point.x, point.y, point.width, point.height);
    last_ = point;
    absolute_ = true;
  }

  void button(Mouse& mouse, Button button, bool down) {
    if (down) {
      pressed_[button] = absolute_;
      mouse.press(button);
    } else {
      const auto it = pressed_.find(button);
      if (it != pressed_.end()) {
        select(mouse, it->second);
        pressed_.erase(it);
      }
      mouse.release(button);
    }
  }

  bool clear(Mouse* mouse) {
    if (pressed_.empty()) return true;
    if (!mouse) return false;
    for (const auto& entry : pressed_) {
      select(*mouse, entry.second);
      mouse->release(entry.first);
    }
    pressed_.clear();
    return true;
  }

 private:
  void select(Mouse& mouse, bool use_absolute) {
    if (use_absolute)
      absolute(mouse, last_);
    else
      relative(mouse, 0, 0);
  }
  bool absolute_ = false;
  MonitorBounds last_{0, 0, 1, 1};
  std::map<Button, bool> pressed_;
};
