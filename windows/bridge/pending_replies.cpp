#include "pending_replies.h"
#include <commctrl.h>

namespace hardware_simulator {

namespace {
const wchar_t kMessageName[] = L"CloudPlayPlus.HardwareSimulator.Completion";
UINT CompletionMessage() {
  static const UINT message = RegisterWindowMessageW(kMessageName);
  return message;
}
struct Job {
  HWND window;
  uintptr_t id;
  bool (*operation)();
};

void CALLBACK Execute(PTP_CALLBACK_INSTANCE, void* context) {
  std::unique_ptr<Job> job(static_cast<Job*>(context));
  bool ok = false;
  try {
    ok = job->operation();
  } catch (...) {
    // Never propagate through a Windows thread pool callback.
  }
  PostMessageW(job->window, CompletionMessage(), job->id, ok);
}
}  // namespace

PendingReplies::PendingReplies(std::function<bool()> available)
    : available_(std::move(available)) {
  if (!CompletionMessage()) return;
  window_ = CreateWindowExW(0, L"STATIC", nullptr, 0, 0, 0, 0, 0,
                            HWND_MESSAGE, nullptr, nullptr, nullptr);
  if (window_ && !SetWindowSubclass(window_, Receive, 1, reinterpret_cast<DWORD_PTR>(this))) {
    DestroyWindow(window_);
    window_ = nullptr;
  }
}

PendingReplies::~PendingReplies() {
  replies_.Clear();
  if (window_) {
    RemoveWindowSubclass(window_, Receive, 1);
    DestroyWindow(window_);
  }
}

LRESULT CALLBACK PendingReplies::Receive(HWND window, UINT message, WPARAM id,
                                        LPARAM value, UINT_PTR, DWORD_PTR data) {
  if (message != CompletionMessage()) return DefSubclassProc(window, message, id, value);
  auto& self = *reinterpret_cast<PendingReplies*>(data);
  // IDs are process-wide even when Windows recycles the HWND.
  auto result = self.replies_.Take(id);
  if (result && self.available_()) result->Success(flutter::EncodableValue(value != 0));
  return 0;
}

void PendingReplies::Run(std::unique_ptr<Result> result, bool (*operation)()) {
  HMODULE module = nullptr;
  if (!window_ || !GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
          GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
          kMessageName, &module)) {
    result->Success(flutter::EncodableValue(false));
    return;
  }
  const auto id = replies_.Add(std::move(result));
  // The pool owns submitted jobs and keeps the DLL loaded until return.
  // Both jobs use independent WTS/service calls, never the shared input client.
  TP_CALLBACK_ENVIRON environment;
  InitializeThreadpoolEnvironment(&environment);
  SetThreadpoolCallbackLibrary(&environment, module);
  SetThreadpoolCallbackRunsLong(&environment);
  auto* job = new Job{window_, id, operation};
  if (!TrySubmitThreadpoolCallback(Execute, job, &environment)) {
    delete job;
    result = replies_.Take(id);
  }
  DestroyThreadpoolEnvironment(&environment);
  if (result) result->Success(flutter::EncodableValue(false));
}

}  // namespace hardware_simulator
