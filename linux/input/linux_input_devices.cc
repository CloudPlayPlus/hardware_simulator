#include "linux_input_devices.h"

LinuxInputDevices& LinuxInputDevices::shared() {
  static LinuxInputDevices devices;
  return devices;
}

bool LinuxInputDevices::keyboard_available() {
  std::lock_guard<std::mutex> lock(mutex_);
  return keyboard_.initialize() == 0;
}

int LinuxInputDevices::key(int code, bool down) {
  std::lock_guard<std::mutex> lock(mutex_);
  return keyboard_.send(code, down);
}

bool LinuxInputDevices::ensure_mouse(std::string& error) {
  std::lock_guard<std::mutex> lock(mutex_);
  error.clear();
  if (mouse_) return true;
  auto mouse = inputtino::Mouse::create({
      .name = "CloudPlayPlus Mouse passthrough",
      .vendor_id = 0xBEEF,
      .product_id = 0xDEAD,
      .version = 0x111,
  });
  if (!mouse) {
    error = mouse.getErrorMessage();
    return false;
  }

  mouse_ = std::make_unique<LinuxMouse>(std::move(*mouse));
  return true;
}

void LinuxInputDevices::relative(int x, int y) {
  std::lock_guard<std::mutex> lock(mutex_);
  buttons_.relative(*mouse_, x, y);
}

void LinuxInputDevices::absolute(MonitorBounds point) {
  std::lock_guard<std::mutex> lock(mutex_);
  buttons_.absolute(*mouse_, point);
}

void LinuxInputDevices::button(inputtino::Mouse::MOUSE_BUTTON button,
                               bool down) {
  std::lock_guard<std::mutex> lock(mutex_);
  buttons_.button(*mouse_, button, down);
}

void LinuxInputDevices::scroll(int vertical, int horizontal) {
  std::lock_guard<std::mutex> lock(mutex_);
  if (vertical) mouse_->vertical_scroll(vertical);
  if (horizontal) mouse_->horizontal_scroll(horizontal);
}

LinuxInputDevices::ClearResult LinuxInputDevices::clear() {
  // Never let a new down overtake an old up. Always attempt both releases.
  std::lock_guard<std::mutex> lock(mutex_);
  const bool mouse_ok = buttons_.clear(mouse_.get());
  return {mouse_ok, keyboard_.clear()};
}

bool linux_mouse_button(int button_id,
                               inputtino::Mouse::MOUSE_BUTTON* button) {
  switch (button_id) {
    case 1:
      *button = inputtino::Mouse::LEFT;
      return true;
    case 2:
      *button = inputtino::Mouse::MIDDLE;
      return true;
    case 3:
      *button = inputtino::Mouse::RIGHT;
      return true;
    case 4:
      *button = inputtino::Mouse::SIDE;
      return true;
    case 5:
      *button = inputtino::Mouse::EXTRA;
      return true;
    default:
      return false;
  }
}
