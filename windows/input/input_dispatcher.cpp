#include "input_dispatcher.h"
#include "dispatch_policy.h"
#include "../cpp_log_shim.h"
#include "../service/desktop_service_input_client.h"

namespace hardware_simulator {

HDESK syncThreadDesktop() {
    auto hDesk = OpenInputDesktop(DF_ALLOWOTHERACCOUNTHOOK, FALSE, GENERIC_ALL);
    if (!hDesk) return nullptr;
    SetThreadDesktop(hDesk);
    CloseDesktop(hDesk);
    // Preserve the legacy retry token. Never dereference this handle.
    return hDesk;
}

bool send_input(INPUT& i) {
  const bool reseed = i.type == INPUT_MOUSE && i.mi.dwExtraInfo == kCursorReseedExtraInfo;
  const bool queued = DispatchInput(reseed,
      [&] { return DesktopServiceInputClient::Instance().SendInputMessage(i); },
      [&] { return SendInput(1, &i, sizeof(INPUT)) == 1; }, syncThreadDesktop);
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

bool send_input_verified(INPUT& i) {
  const bool reseed = i.type == INPUT_MOUSE &&
                      i.mi.dwExtraInfo == kCursorReseedExtraInfo;
  if (!reseed && DesktopServiceInputClient::Instance().SendInputMessage(i))
    return true;
  if (SendInput(1, &i, sizeof(INPUT)) == 1) return true;
  syncThreadDesktop();
  return SendInput(1, &i, sizeof(INPUT)) == 1;
}

}  // namespace hardware_simulator
