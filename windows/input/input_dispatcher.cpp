#include "input_dispatcher.h"
#include "input_desktop_operation.h"
#include "../cpp_log_shim.h"
#include "../service/desktop_service_input_client.h"

namespace hardware_simulator {

DispatchResult DispatchDesktopInput(INPUT i) {
  const bool reseed = i.type == INPUT_MOUSE && i.mi.dwExtraInfo == kCursorReseedExtraInfo;
  auto local = [&] { return SendInput(1, &i, sizeof(INPUT)) == 1; };
  return DispatchInput(reseed,
      [&] { return DesktopServiceInputClient::Instance().SendInputMessage(i); },
      local, [&] { return SendWithDesktopRetry(local); });
}

bool send_input(INPUT& i) {
  const bool queued = DispatchDesktopInput(i) == DispatchResult::queued;
#if defined(CPP_LOG_AVAILABLE) && defined(CPP_INPUT_MAPPING_DIAGNOSTICS)
    if (i.type == INPUT_MOUSE) {
        static thread_local ULONGLONG next_log = 0;
        const auto now = GetTickCount64();
        if (now >= next_log) {
            next_log = now + 1000;
            CPPLOG_INFO("INPUT_MAPPING", "stage=native.route pid=%lu tid=%lu queued=%d flags=0x%lx absolute=%ld,%ld",
                GetCurrentProcessId(), GetCurrentThreadId(), queued,
                i.mi.dwFlags, i.mi.dx, i.mi.dy);
        }
    }
#endif
  return queued;
}

}  // namespace hardware_simulator
