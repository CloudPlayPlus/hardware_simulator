#pragma once
#include <memory>
#include <mutex>
#include <string>

#include "linux_keyboard.h"
#include "linux_mouse.h"
#include "linux_mouse_state.h"

// One pair of lazily opened devices per process. Engine teardown must not
// clear held input belonging to another registration.
class LinuxInputDevices {
 public:
  static LinuxInputDevices& shared();
  bool keyboard_available();
  int key(int code, bool down);
  bool ensure_mouse(std::string& error);
  void relative(int x, int y);
  void absolute(MonitorBounds point);
  // Gamescope bypasses uinput but must keep its ordering with button events.
  template <class Pointer>
  bool gamescope(Pointer& pointer, double x, double y) {
    std::lock_guard<std::mutex> lock(mutex_);
    return pointer.move(x, y);
  }
  void button(inputtino::Mouse::MOUSE_BUTTON button, bool down);
  void scroll(int vertical, int horizontal);
  struct ClearResult {
    bool mouse_ok;
    int keyboard_error;
  };
  ClearResult clear();

 private:
  LinuxInputDevices() = default;
  std::mutex mutex_;
  LinuxKeyboard keyboard_;
  std::unique_ptr<LinuxMouse> mouse_;
  LinuxMouseState<LinuxMouse> buttons_;
};

bool linux_mouse_button(int id, inputtino::Mouse::MOUSE_BUTTON* button);
