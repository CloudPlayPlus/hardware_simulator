#include "native_host_input.h"

#include <algorithm>
#include <atomic>
#include <cstring>
#include <mutex>

#include "../../common/host_input/dispatcher.h"
#include "../../common/host_input/probe.h"
#include "../cpp_log_shim.h"
#include "../gamepad/gamecontroller_manager.h"
#include "host_keyboard.h"
#include "mouse_injector.h"
#include "mouse_move_timing.h"
#include "runtime_lease.h"
#include "win_input_runtime.h"

namespace hardware_simulator {
using namespace host_input;

namespace {
// 仅 Open 和最后一次释放串行等待工作线程。收包期间只短持 registry_lock。
std::mutex lifecycle_lock;
std::mutex registry_lock;
DesktopInputs* current = nullptr;
std::weak_ptr<DesktopInputs> shared_inputs;

bool SendRumble(int id, const Gamepads::Feedback& bytes) {
  using Send = int (*)(int64_t, const uint8_t*, int);
  const auto module = GetModuleHandleW(L"flutter_webrtc_plugin.dll");
  if (!module) return false;
  const auto address = GetProcAddress(module, "cpp_host_feedback_v1");
  Send send = nullptr;
  std::memcpy(&send, &address, sizeof(send));
  return send && send(id, bytes.data(), static_cast<int>(bytes.size())) == 1;
}
}  // namespace

class DesktopInputs {
 public:
  DesktopInputs()
      : dispatcher([this](int id, int screen,
                          const Packet& packet) { Inject(id, screen, packet); },
                   &pads_, WindowsHostKeyboard()) {}

 private:
  void Inject(int, int screen, const Packet& packet) {
    if (auto k = std::get_if<Key>(&packet)) {
      runtime_->performKeyEvent(k->code, k->down);
    } else if (auto m = std::get_if<AbsoluteMove>(&packet)) {
      MouseMoveTiming timing;
      performMouseMoveAbsl(m->x, m->y, screen, false, &timing);
      if (timing.route[0] == 'l')
        ++local;
      else if (timing.route[0] == 'q')
        ++queued;
      else if (timing.route[0] == 'u')
        ++unmapped;
      else
        ++failed;
    } else if (auto r = std::get_if<RelativeMove>(&packet)) {
      performMouseMoveRelative(r->dx, r->dy);
    } else if (auto b = std::get_if<MouseButton>(&packet)) {
      performMouseButton(b->id, !b->down);
    } else if (auto scroll = std::get_if<Scroll>(&packet)) {
      if (scroll->kind == 2)
        performTrackpadScroll(scroll->dx, scroll->dy);
      else
        performMouseScroll(scroll->dx, scroll->dy);
    }
  }

  RuntimeLease<WinInputRuntime> runtime_;
  Gamepads pads_{
      {GameControllerManager::CreateGameController,
       [](int device, const Gamepad& p) {
         return GameControllerManager::UpdateNative(
             device, {p.buttons, p.lt, p.rt, p.lx, p.ly, p.rx, p.ry});
       },
       [](int device) {
         return GameControllerManager::RemoveGameController(device, true);
       },
       SendRumble}};

 public:
  std::atomic<int64_t> local{0}, queued{0}, failed{0}, unmapped{0};
  Dispatcher dispatcher;
};

int NativeHostInput::Open(bool coalesce, const std::string& pair,
                          bool gamepad_only) {
  std::lock_guard<std::mutex> lifecycle(lifecycle_lock);
  if (!inputs_) {
    inputs_ = shared_inputs.lock();
    if (!inputs_) {
      inputs_ = std::make_shared<DesktopInputs>();
      std::lock_guard<std::mutex> lock(registry_lock);
      current = inputs_.get();
      shared_inputs = inputs_;
    }
  }
  auto& d = inputs_->dispatcher;
  ids_.erase(std::remove_if(ids_.begin(), ids_.end(),
                            [&](int id) { return d.Probe(id, 0) < 0; }),
             ids_.end());
  const int id = d.Open(coalesce, pair, gamepad_only);
  if (id > 0) ids_.push_back(id);
  return id;
}

NativeHostInput::~NativeHostInput() {
  if (!inputs_) return;
  std::lock_guard<std::mutex> lifecycle(lifecycle_lock);
  for (const int id : ids_) inputs_->dispatcher.Close(id);
  if (inputs_.use_count() == 1) {
    std::lock_guard<std::mutex> lock(registry_lock);
    current = nullptr;
  }
  inputs_.reset();  // 最后一个引擎完成所有释放后才允许创建下一代。
}

// 版本化本机 ABI。收包回调只访问队列，不直接执行系统输入。
extern "C" __declspec(dllexport) int64_t cpp_host_receive_v1(int64_t id,
                                                             const char* bytes,
                                                             int size,
                                                             int binary) {
  std::lock_guard<std::mutex> lock(registry_lock);
  if (!current || id <= 0 || id > INT_MAX || size < 0) return -1;
  return current->dispatcher.Receive(static_cast<int>(id),
                                     reinterpret_cast<const uint8_t*>(bytes),
                                     static_cast<size_t>(size), binary != 0);
}

extern "C" __declspec(dllexport) void cpp_host_disconnect_v1(int64_t id) {
  std::lock_guard<std::mutex> lock(registry_lock);
  if (current && id > 0 && id <= INT_MAX)
    current->dispatcher.Close(static_cast<int>(id));
}

extern "C" __declspec(dllexport) int cpp_host_configure_v1(int id, int level,
                                                           int screen, int raw,
                                                           int login) {
  std::lock_guard<std::mutex> lock(registry_lock);
  return current &&
         current->dispatcher.Configure(id, {level, screen, raw, login != 0});
}

extern "C" __declspec(dllexport) void cpp_host_complete_v1(int id,
                                                           int64_t ticket) {
  std::lock_guard<std::mutex> lock(registry_lock);
  if (current) current->dispatcher.Complete(id, ticket);
}

extern "C" __declspec(dllexport) int cpp_host_probe_v1(int id, int64_t ticket,
                                                       double* values,
                                                       int count) {
  std::lock_guard<std::mutex> lock(registry_lock);
  if (!current) return -1;
  return ProbeInputs(*current, id, ticket, values, count);
}
}  // namespace hardware_simulator
