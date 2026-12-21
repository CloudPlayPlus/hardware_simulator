#include <chrono>
#include <cstdlib>
#include <functional>
#include <future>
#include <iostream>
#include <set>
#include <vector>
#include <inputtino/input.hpp>
#include "../input/linux_input_devices.h"
#include "../input/linux_mouse.h"
namespace {
struct Event { unsigned type, code; int value; };
std::vector<Event> events;
thread_local std::function<void(unsigned)> before_release;
int created = 0, creation_error = 0, write_error = 0, sync_error = 0;
#define check(ok) do { \
  if (!(ok)) { \
    std::cerr << "Failed at line " << __LINE__ << ": " << #ok << "\n"; \
    std::abort(); \
  } \
} while (false)
int sum(unsigned code) {
  int total = 0;
  for (const auto& event : events) {
    if (event.type == EV_REL && event.code == code) total += event.value;
  }
  return total;
}
}
// 拦截内核边界，不创建真实设备或向桌面发送输入。
extern "C" int __wrap_libevdev_uinput_create_from_device(const libevdev* dev, int, libevdev_uinput** out) {
  if (creation_error) return creation_error;
  if (libevdev_has_event_code(dev, EV_KEY, KEY_A)) {
    check(libevdev_has_event_type(dev, EV_REP));
    check(libevdev_has_event_code(dev, EV_KEY, KEY_RIGHTCTRL));
  }
  *out = reinterpret_cast<libevdev_uinput*>(static_cast<uintptr_t>(++created));
  return 0;
}
extern "C" void __wrap_libevdev_uinput_destroy(libevdev_uinput*) {}
extern "C" int __wrap_libevdev_uinput_write_event(const libevdev_uinput*, unsigned type, unsigned code, int value) {
  if (write_error) return write_error;
  if (type == EV_SYN && sync_error) return sync_error;
  if (type == EV_KEY && value == 0 && before_release) before_release(code);
  events.push_back({type, code, value});
  return 0;
}
// Pause the old session at the virtual device boundary. A new drag must
// wait for both halves of clear(), including the last keyboard release.
void check_concurrent_clear(unsigned pause_at) {
  using namespace std::chrono_literals;
  auto& devices = LinuxInputDevices::shared();
  devices.button(inputtino::Mouse::LEFT, true);
  check(devices.key(0x41, true) == 0);
  events.clear();
  std::promise<void> paused, resume, attempting;
  auto gate = resume.get_future();
  auto clearing = std::async(std::launch::async, [&] {
    before_release = [&](unsigned code) {
      if (code != pause_at) return;
      paused.set_value();
      check(gate.wait_for(5s) == std::future_status::ready);
    };
    return devices.clear();
  });
  check(paused.get_future().wait_for(5s) == std::future_status::ready);
  auto pressing = std::async(std::launch::async, [&] {
    attempting.set_value();
    LinuxInputDevices::shared().button(inputtino::Mouse::LEFT, true);
  });
  check(attempting.get_future().wait_for(5s) == std::future_status::ready);
  check(pressing.wait_for(100ms) == std::future_status::timeout);
  resume.set_value();
  const auto result = clearing.get();
  check(result.mouse_ok && result.keyboard_error == 0);
  pressing.get();
  check(devices.clear().mouse_ok);
  std::vector<int> buttons;
  for (const auto& event : events) {
    if (event.type == EV_KEY && event.code == BTN_LEFT) buttons.push_back(event.value);
  }
  check(buttons == std::vector<int>({0, 1, 0}));
}

int main() {
  check(LinuxKeyboard::keycode(0x41) == KEY_A);
  check(LinuxKeyboard::keycode(0xA3) == KEY_RIGHTCTRL);
  check(LinuxKeyboard::keycode(0x7B) == KEY_F12);
  check(LinuxKeyboard::keycode(0x2C) == KEY_SYSRQ);
  check(LinuxKeyboard::keycode(0x90) == KEY_NUMLOCK);
  check(LinuxKeyboard::keycode(0x10041) == 0);
  check(LinuxKeyboard::keycode(-1) == 0);
  {
    LinuxKeyboard keyboard;
    creation_error = -EACCES;
    check(keyboard.send(0x41, true) == -EACCES);
    creation_error = 0;
    check(keyboard.send(0x41, true) == 0);
    check(events.size() == 2 && events[0].code == KEY_A && events[0].value == 1);
    check(keyboard.send(0x41, true) == 0 && events.size() == 2);
    check(keyboard.send(0xA3, true) == 0);
    write_error = -EIO;
    check(keyboard.clear() == -EIO);
    write_error = 0;
    events.clear();
    check(keyboard.clear() == 0 && events.size() == 3);
    check(events[0].value == 0 && events[1].value == 0);
    check(keyboard.send(0x41, false) == 0 && events.size() == 3);
    events.clear();
    check(keyboard.send(0x41, true) == 0);
    check(keyboard.send(0x41, false) == 0);
    check(events.size() == 4 && events[2].code == KEY_A && events[2].value == 0);
    check(keyboard.send(0xA3, true) == 0);
    events.clear();
  }
  check(events.size() == 2 && events[0].code == KEY_RIGHTCTRL && events[0].value == 0);
  {
    LinuxKeyboard keyboard;
    for (bool down : {true, false}) {
      events.clear();
      sync_error = -EIO;
      check(keyboard.send(0x41, down) == -EIO);
      check(events.size() == 1 && events[0].type == EV_KEY);
      check(keyboard.send(0x41, down) == -EIO);
      check(events.size() == 1);
      sync_error = 0;
      check(keyboard.send(0x41, down) == 0);
      check(events.size() == 2 && events[1].type == EV_SYN);
      check(keyboard.send(0x41, down) == 0 && events.size() == 2);
    }
  }
  auto result = inputtino::Mouse::create();
  check(static_cast<bool>(result));
  LinuxMouse mouse(std::move(*result));
  events.clear();
  mouse.vertical_scroll(80);
  check(sum(REL_WHEEL) == 0 && sum(REL_WHEEL_HI_RES) == 80);
  mouse.vertical_scroll(80);
  mouse.vertical_scroll(80);
  check(sum(REL_WHEEL) == 2 && sum(REL_WHEEL_HI_RES) == 240);
  events.clear();
  mouse.horizontal_scroll(-60);
  mouse.horizontal_scroll(-60);
  check(sum(REL_HWHEEL) == -1 && sum(REL_HWHEEL_HI_RES) == -120);
  mouse.vertical_scroll(60);
  mouse.vertical_scroll(-60);
  check(sum(REL_WHEEL) == 0);
  events.clear();
  mouse.vertical_scroll(60);
  mouse.move_abs(10, 10, 100, 100);
  mouse.vertical_scroll(60);
  check(sum(REL_WHEEL) == 0);
  mouse.vertical_scroll(60);
  check(sum(REL_WHEEL) == 1);
  mouse.move(0, 0);
  mouse.vertical_scroll(60);
  check(sum(REL_WHEEL) == 2);
  auto& first = LinuxInputDevices::shared();
  auto& second = LinuxInputDevices::shared();
  events.clear();
  creation_error = -EACCES;
  check(!first.keyboard_available());
  std::string error;
  check(!first.ensure_mouse(error) && !error.empty());
  check(first.clear().mouse_ok && events.empty());
  creation_error = 0;
  const int before = created;
  check(first.keyboard_available() && second.keyboard_available());
  check(first.key(0x41, true) == 0 && second.key(0x41, true) == 0);
  check(created == before + 1 && events.size() == 2);
  check(second.key(0xA3, true) == 0);
  check(first.ensure_mouse(error) && second.ensure_mouse(error));
  check(error.empty() && created == before + 3);
  first.absolute({5, 6, 100, 100});
  first.button(inputtino::Mouse::LEFT, true);
  second.relative(2, -1);
  second.button(inputtino::Mouse::RIGHT, true);
  events.clear();
  const auto result_clear = second.clear();
  check(result_clear.mouse_ok && result_clear.keyboard_error == 0);
  std::set<unsigned> released;
  for (const auto& event : events) {
    if (event.type != EV_KEY) continue;
    check(event.value == 0 && released.insert(event.code).second);
  }
  check(released == std::set<unsigned>({BTN_LEFT, BTN_RIGHT, KEY_A, KEY_RIGHTCTRL}));
  events.clear();
  check(first.clear().keyboard_error == 0);
  for (const auto& event : events) check(event.type == EV_SYN);
  check_concurrent_clear(BTN_LEFT);
  check_concurrent_clear(KEY_A);
  std::cout << "Linux keyboard, mouse and shared cleanup checks passed\n";
}
