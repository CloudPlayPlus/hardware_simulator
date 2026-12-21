#pragma once
#include "touch_pen_controller.h"
#include <optional>

namespace hardware_simulator {

class WinInputRuntime {
 private:
  std::recursive_mutex mutex_;
  RepeatState state_;
  void Tick();

 public:
  TouchPenController pointers{mutex_, state_};
  WinInputRuntime();
  ~WinInputRuntime();
  void SetAutoRepeatEnabled(bool enabled);
  void performKeyEvent(uint16_t code, bool down, bool repeat = false);
  void clearAllPressedEvents();

 private:
  std::optional<RepeatMonitor> monitor_;
};

}  // namespace hardware_simulator
