#pragma once

#include <windows.h>
#include <functional>
#include <thread>
#include <vector>
#include "../cpp_log_shim.h"

inline bool IsSystemDisplayProcess() {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return false;
  DWORD bytes = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &bytes);
  std::vector<unsigned char> storage(bytes);
  const bool system = bytes && GetTokenInformation(token, TokenUser, storage.data(), bytes, &bytes) &&
      IsWellKnownSid(reinterpret_cast<TOKEN_USER*>(storage.data())->User.Sid, WinLocalSystemSid);
  CloseHandle(token);
  return system;
}

namespace hardware_simulator {

enum class DesktopWorkerMode { attachFirst, retryInput };

// CloseDesktop cannot release a desktop while a thread is attached to it.
// A dedicated thread lets us join before closing, including on failure.
inline bool RunDesktopWorker(const std::function<bool()>& operation,
                             DesktopWorkerMode mode) {
  HDESK desktop = nullptr;
  bool success = false;
  try {
    std::thread worker([&] {
      try {
        if (mode == DesktopWorkerMode::retryInput && operation()) {
          success = true;
          return;
        }
        desktop = OpenInputDesktop(0, FALSE, GENERIC_ALL);
        if (!desktop || !SetThreadDesktop(desktop)) {
          CPPLOG_WARN("DESKTOP", "Cannot attach worker to input desktop error=%lu", GetLastError());
          return;
        }
        success = operation();
      } catch (...) {
        CPPLOG_WARN("DESKTOP", "Desktop operation failed with an exception");
      }
    });
    worker.join();
  } catch (...) {
    CPPLOG_WARN("DESKTOP", "Cannot create desktop worker");
  }
  if (desktop) CloseDesktop(desktop);
  return success;
}

// One immediate attempt, one on a fresh thread and at most one after attach.
template <typename Send>
bool SendWithDesktopRetry(Send send) {
  return send() || RunDesktopWorker(send, DesktopWorkerMode::retryInput);
}

}  // namespace hardware_simulator

// SYSTEM 的隐藏 Flutter 窗口属于 Default；显示设置必须在当前输入桌面执行。
inline bool RunDisplayOperationOnInputDesktop(const std::function<bool()>& operation,
                                              bool system = IsSystemDisplayProcess()) {
  if (!system) return operation();
  return hardware_simulator::RunDesktopWorker(
      operation, hardware_simulator::DesktopWorkerMode::attachFirst);
}
