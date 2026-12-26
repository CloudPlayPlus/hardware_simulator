#import "CPPHostInput.h"
#include <dlfcn.h>
#include "../../../common/host_input/probe.h"

using namespace hardware_simulator::host_input;

namespace {
bool Feedback(int id, const Gamepads::Feedback& bytes) {
  using Send = int (*)(int64_t, const uint8_t*, int);
  static auto send = reinterpret_cast<Send>(dlsym(RTLD_DEFAULT, "cpp_host_feedback_v1"));
  return send && send(id, bytes.data(), static_cast<int>(bytes.size())) == 1;
}

// MacKeyMap 将通用 Shift/Control/Option 映射到各自的左键。
uint8_t Normalize(uint8_t code) {
  switch (code) {
    case 16: return 0xa0;
    case 17: return 0xa2;
    case 18: return 0xa4;
    default: return code;
  }
}

struct DesktopInputs {
  id<CPPHostBackend> backend;
  std::atomic<int64_t> local{0}, queued{0}, failed{0}, unmapped{0};
  Gamepads pads;
  Dispatcher dispatcher;

  explicit DesktopInputs(id<CPPHostBackend> target)
      : backend(target),
        pads({
            [this](Gamepads::Rumble notify) {
              @autoreleasepool {
                return [backend createPad:^(uint8_t low, uint8_t high) { notify(low, high); }];
              }
            },
            [this](int device, const Gamepad& p) {
              @autoreleasepool {
                return [backend updatePad:device buttons:p.buttons lt:p.lt rt:p.rt
                                       lx:p.lx ly:p.ly rx:p.rx ry:p.ry];
              }
            },
            [this](int device) {
              @autoreleasepool { return [backend removePad:device]; }
            },
            Feedback}),
        dispatcher([this](int id, int raw, const Packet& packet) {
          @autoreleasepool { Inject(id, static_cast<uint32_t>(raw), packet); }
        }, &pads, {Normalize, {}}) {}

  void Inject(int id, uint32_t raw, const Packet& packet) {
    if (auto m = std::get_if<AbsoluteMove>(&packet)) {
      const int result = [backend moveAbsolute:m->x y:m->y display:raw];
      if (result > 0) ++local;
      else if (result == 0) ++unmapped;
      else ++failed;
    } else if (auto r = std::get_if<RelativeMove>(&packet)) {
      [backend moveRelative:r->dx y:r->dy display:raw];
    } else if (auto b = std::get_if<MouseButton>(&packet)) {
      [backend button:b->id down:b->down session:id display:raw];
    } else if (auto k = std::get_if<Key>(&packet)) {
      [backend key:k->code down:k->down];
    } else if (auto s = std::get_if<Scroll>(&packet)) {
      [backend scroll:s->dx y:s->dy precise:s->kind == 2 phase:s->phase momentum:s->momentum];
    }
  }
};
std::atomic<DesktopInputs*> current{nullptr};
}  // namespace

// 每个引擎管理自己的句柄，进程内仅有一个物理键鼠提交点。
int CPPOpenHostInput(id<CPPHostBackend> backend, BOOL coalesce) {
  static DesktopInputs inputs(backend);
  current.store(&inputs);
  return inputs.dispatcher.Open(coalesce);
}

BOOL CPPHostInputExists(int handle) {
  auto* inputs = current.load();
  return inputs && inputs->dispatcher.Probe(handle, 0) >= 0;
}

#define HOST_API extern "C" __attribute__((visibility("default"), used))
HOST_API int64_t cpp_host_receive_v1(int64_t id, const char* bytes, int size, int binary) {
  auto* inputs = current.load();
  if (!inputs || id <= 0 || id > INT_MAX || size < 0) return -1;
  return inputs->dispatcher.Receive(static_cast<int>(id),
      reinterpret_cast<const uint8_t*>(bytes), static_cast<size_t>(size), binary != 0);
}

HOST_API void cpp_host_disconnect_v1(int64_t id) {
  auto* inputs = current.load();
  if (inputs && id > 0 && id <= INT_MAX) inputs->dispatcher.Close(static_cast<int>(id));
}

HOST_API int cpp_host_configure_v1(int id, int level, int screen, int raw, int login) {
  auto* inputs = current.load();
  return inputs && !login && inputs->dispatcher.Configure(id, {level, screen, raw, false});
}

HOST_API int cpp_host_probe_v1(int id, int64_t ticket, double* values, int count) {
  auto* inputs = current.load();
  return inputs ? ProbeInputs(*inputs, id, ticket, values, count) : -1;
}

HOST_API void cpp_host_complete_v1(int id, int64_t ticket) {
  if (auto* inputs = current.load()) inputs->dispatcher.Complete(id, ticket);
}

HOST_API void cpp_host_fallback_v1(int id, int64_t ticket, float x, float y, int button, int pen) {
  if (auto* inputs = current.load())
    inputs->dispatcher.Fallback(id, ticket, {x, y, button, pen != 0});
}
