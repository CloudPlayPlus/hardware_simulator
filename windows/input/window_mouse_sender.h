#pragma once

#include "../include/hardware_simulator/window_mouse.h"

namespace hardware_simulator {

// Explicit OS boundary so tests never need a live input desktop.
struct WindowMouseSender {
  decltype(&GetSystemMetrics) metric;
  decltype(&MonitorFromPoint) monitor;
  decltype(&GetClipCursor) clip;
  decltype(&SendInput) send;

  bool Send(POINT screen, UINT kind, int delta, WindowTarget target = {}) const;
  bool Submit(WindowTarget target, INPUT* batch, UINT count) const;
  bool Release(UINT up_kind) const;
};

}  // namespace hardware_simulator
