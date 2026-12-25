#pragma once

#include <windows.h>

#include <chrono>
#include <cstdint>

namespace hardware_simulator {

// One opt-in mouseMoveA reply. The WebRTC receive side uses this same
// monotonic clock. Never send a position, window name or input payload.
struct MouseMoveTiming {
  static std::int64_t NowUs() {
    using namespace std::chrono;
    return duration_cast<microseconds>(steady_clock::now().time_since_epoch())
        .count();
  }

  const std::int64_t native_us = NowUs();
  std::int64_t map_us = 0;
  std::int64_t service_us = 0;
  std::int64_t send_us = 0;
  std::int64_t retry_us = 0;
  std::int64_t sample_us = 0;
  int attempts = 0;
  DWORD error = ERROR_SUCCESS;
  const char* route = "unmapped";
};

}  // namespace hardware_simulator
