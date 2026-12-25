#pragma once

#include <windows.h>

namespace hardware_simulator {

// Explicit OS boundary so tests never need a live input desktop.
struct WindowMouseSender {
  decltype(&GetSystemMetrics) metric;
  decltype(&MonitorFromPoint) monitor;
  decltype(&GetClipCursor) clip;
  decltype(&SendInput) send;

  bool Send(POINT screen, UINT kind, int delta) const;
  bool Release(UINT up_kind) const;
};

}  // namespace hardware_simulator
