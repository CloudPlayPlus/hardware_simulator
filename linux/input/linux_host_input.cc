#include "linux_host_input.h"

#include <climits>

#include "../../common/host_input/probe.h"
#include "../gamepad/linux_gamepads.h"
#include "linux_input_devices.h"

using namespace hardware_simulator::host_input;

namespace {

uint8_t normalize_key(uint8_t code) {
  switch (code) {
    case 0x10: return 0xa0;
    case 0x11: return 0xa2;
    case 0x12: return 0xa4;
    default: return code;
  }
}

struct DesktopInputs {
  LinuxInputDevices& devices = LinuxInputDevices::shared();
  LinuxMonitorCache monitors;
  LinuxGamepads controllers;
  std::atomic<int64_t> local{0}, queued{0}, failed{0}, unmapped{0};
  Gamepads pads{
      {[this](Gamepads::Rumble) { return controllers.create(); },
       [this](int device, const Gamepad& state) {
         return controllers.apply(device, state);
       },
       [this](int device) { return controllers.remove(device); },
       [](int, const Gamepads::Feedback&) { return false; }}};
  Dispatcher dispatcher{
      [this](int, int raw, const Packet& packet) { inject(raw, packet); },
      &pads,
      {normalize_key, {}}};

  void inject(int raw, const Packet& packet) {
    if (const auto* key = std::get_if<Key>(&packet)) {
      if (LinuxKeyboard::keycode(key->code) &&
          devices.key(key->code, key->down) < 0) {
        ++failed;
      }
      return;
    }
    const auto* absolute = std::get_if<AbsoluteMove>(&packet);
    std::optional<MonitorBounds> point;
    if (absolute) {
      point = monitors.map(raw, absolute->x, absolute->y);
      if (!point) {
        ++unmapped;
        return;
      }
    }
    std::string error;
    if (!devices.ensure_mouse(error)) {
      ++failed;
      return;
    }
    if (point) {
      devices.absolute(*point);
      ++local;
    } else if (const auto* relative = std::get_if<RelativeMove>(&packet)) {
      devices.relative(static_cast<int>(std::round(relative->dx)),
                       static_cast<int>(std::round(relative->dy)));
    } else if (const auto* scroll = std::get_if<Scroll>(&packet)) {
      devices.scroll(logical_scroll_to_linux_wheel(scroll->dy, true),
                     logical_scroll_to_linux_wheel(scroll->dx, false));
    } else if (const auto* button = std::get_if<MouseButton>(&packet)) {
      inputtino::Mouse::MOUSE_BUTTON native_button;
      if (linux_mouse_button(button->id, &native_button))
        devices.button(native_button, button->down);
    }
  }
};

std::atomic<DesktopInputs*> current{nullptr};

}  // namespace

int linux_open_host_input(bool coalesce) {
  static DesktopInputs inputs;
  current.store(&inputs);
  return inputs.dispatcher.Open(coalesce);
}

bool linux_host_input_exists(int handle) {
  auto* inputs = current.load();
  return inputs && inputs->dispatcher.Probe(handle, 0) >= 0;
}

#define HOST_API extern "C" __attribute__((visibility("default")))

HOST_API int64_t cpp_host_receive_v1(int64_t id, const char* bytes, int size,
                                     int binary) {
  auto* inputs = current.load();
  if (!inputs || id <= 0 || id > INT_MAX || !bytes || size < 0) return -1;
  return inputs->dispatcher.Receive(static_cast<int>(id),
      reinterpret_cast<const uint8_t*>(bytes), static_cast<size_t>(size),
      binary != 0);
}

HOST_API void cpp_host_disconnect_v1(int64_t id) {
  auto* inputs = current.load();
  if (inputs && id > 0 && id <= INT_MAX)
    inputs->dispatcher.Close(static_cast<int>(id));
}

HOST_API int cpp_host_configure_v1(int id, int level, int screen, int raw,
                                  int login) {
  auto* inputs = current.load();
  return inputs && !login &&
         inputs->dispatcher.Configure(id, {level, screen, raw, false});
}

HOST_API int cpp_host_probe_v1(int id, int64_t ticket, double* values, int count) {
  auto* inputs = current.load();
  return inputs ? ProbeInputs(*inputs, id, ticket, values, count) : -1;
}

HOST_API void cpp_host_complete_v1(int id, int64_t ticket) {
  if (auto* inputs = current.load()) inputs->dispatcher.Complete(id, ticket);
}

HOST_API void cpp_host_fallback_v1(int id, int64_t ticket, float x, float y,
                                   int button, int pen) {
  if (auto* inputs = current.load())
    inputs->dispatcher.Fallback(id, ticket, {x, y, button, pen != 0});
}
