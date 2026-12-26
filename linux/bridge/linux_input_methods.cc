#include <climits>

#include "../display/linux_display.h"
#include "../input/linux_input_devices.h"
#include "../input/linux_host_input.h"
#include "linux_method_helpers.h"
#include "linux_session.h"

using namespace linux_methods;

namespace {
FlMethodResponse* linux_display_error() {
  return FL_METHOD_RESPONSE(fl_method_error_response_new(
      "DISPLAY_UNAVAILABLE",
      "Linux hardware simulation requires an X11 DISPLAY for monitor geometry.",
      nullptr));
}

FlMethodResponse* linux_mouse_error(const std::string& error) {
  std::string message =
      "Linux mouse simulation requires permission to create uinput devices. "
      "Install linux/udev/rules.d/60-cloudplayplus-hardware-simulator.rules "
      "or grant the current user access to /dev/uinput.";
  if (!error.empty()) {
    message += " inputtino error: ";
    message += error;
  }
  return FL_METHOD_RESPONSE(fl_method_error_response_new(
      "UINPUT_UNAVAILABLE", message.c_str(), nullptr));
}

FlMethodResponse* perform_key_event(FlValue* args) {
  bool ok = true;
  int code = get_int_arg(args, "code", &ok);
  bool is_down = get_bool_arg(args, "isDown", &ok);
  if (!ok) {
    return bad_args("Missing or incorrect arguments for KeyPress");
  }

  if (!LinuxKeyboard::keycode(code)) {
    return unsupported("Unsupported Windows virtual-key code.");
  }
  const int result = LinuxInputDevices::shared().key(code, is_down);
  if (result < 0) {
    const std::string message =
        std::string("Linux keyboard requires /dev/uinput access: ") +
        std::strerror(-result);
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "UINPUT_UNAVAILABLE", message.c_str(), nullptr));
  }
  return success_null();
}

FlMethodResponse* perform_mouse_move_relative(FlValue* args) {
  bool ok = true;
  double x = get_double_arg(args, "x", &ok);
  double y = get_double_arg(args, "y", &ok);
  (void)get_int_arg(args, "screenId", &ok);
  if (!ok || !std::isfinite(x) || !std::isfinite(y) ||
      x < INT_MIN || x > INT_MAX || y < INT_MIN || y > INT_MAX) {
    return bad_args("Missing or incorrect arguments for mouseMoveR");
  }

  std::string error;
  if (!LinuxInputDevices::shared().ensure_mouse(error))
    return linux_mouse_error(error);
  LinuxInputDevices::shared().relative(static_cast<int>(std::round(x)),
                                       static_cast<int>(std::round(y)));
  return success_null();
}

FlMethodResponse* perform_mouse_move_absolute(
    LinuxGamescopePointer* gamescope_pointer, FlValue* args) {
  bool ok = true;
  double x = get_double_arg(args, "x", &ok);
  double y = get_double_arg(args, "y", &ok);
  int screen_id = get_int_arg(args, "screenId", &ok);
  if (!ok || !std::isfinite(x) || !std::isfinite(y)) {
    return bad_args("Missing or incorrect arguments for mouseMoveA");
  }

  if (gamescope_pointer != nullptr) {
    // Gamescope 的合成画面是单一采集源。旧版 Gamescope 不转发虚拟鼠标绝对轴。
    if (screen_id != 0)
      return bad_args("Invalid Gamescope screenId for mouseMoveA");
    if (LinuxInputDevices::shared().gamescope(*gamescope_pointer, x, y))
      return success_null();
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "DISPLAY_UNAVAILABLE", "Gamescope mouse focus is unavailable.",
        nullptr));
  }

  std::string error;
  if (!LinuxInputDevices::shared().ensure_mouse(error))
    return linux_mouse_error(error);
  const auto monitors = linux_monitors();
  if (monitors.empty()) return linux_display_error();
  const auto point = map_monitor_point(monitors, screen_id, x, y);
  if (!point) return bad_args("Invalid screenId for mouseMoveA");
  LinuxInputDevices::shared().absolute(*point);
  return success_null();
}

FlMethodResponse* perform_mouse_button(FlValue* args) {
  bool ok = true;
  int button_id = get_int_arg(args, "buttonId", &ok);
  bool is_down = get_bool_arg(args, "isDown", &ok);
  if (!ok) {
    return bad_args("Missing or incorrect arguments for mousePress");
  }
  inputtino::Mouse::MOUSE_BUTTON button;
  if (!linux_mouse_button(button_id, &button)) {
    return unsupported("Unsupported mouse button id.");
  }

  std::string error;
  if (!LinuxInputDevices::shared().ensure_mouse(error))
    return linux_mouse_error(error);
  LinuxInputDevices::shared().button(button, is_down);
  return success_null();
}

FlMethodResponse* perform_mouse_scroll(FlValue* args) {
  bool ok = true;
  double dx = get_double_arg(args, "dx", &ok);
  double dy = get_double_arg(args, "dy", &ok);
  if (!ok) {
    return bad_args("Missing or incorrect arguments for mouseScroll");
  }

  std::string error;
  if (!LinuxInputDevices::shared().ensure_mouse(error))
    return linux_mouse_error(error);
  LinuxInputDevices::shared().scroll(logical_scroll_to_linux_wheel(dy, true),
                                     logical_scroll_to_linux_wheel(dx, false));
  return success_null();
}

FlMethodResponse* clear_all_pressed_events() {
  const auto [mouse_ok, result] = LinuxInputDevices::shared().clear();
  if (!mouse_ok) return linux_mouse_error("");
  if (result < 0) {
    return FL_METHOD_RESPONSE(fl_method_error_response_new(
        "UINPUT_UNAVAILABLE", std::strerror(-result), nullptr));
  }
  return success_null();
}

}  // namespace

FlMethodResponse* LinuxSession::input(const char* method, FlValue* args) {
  FlMethodResponse* response = nullptr;
  if (strcmp(method, "openNativeHostInput") == 0) {
    if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_BOOL)
      return bad_args("Expected native input coalescing flag.");
    // Gamescope 的定位使用 GTK 显示和错误陷阱，仅在平台线程运行。
    if (gamescope_pointer) return success_null();
    for (auto it = native_inputs_.begin(); it != native_inputs_.end();) {
      if (!linux_host_input_exists(*it))
        it = native_inputs_.erase(it);
      else
        ++it;
    }
    const int handle = linux_open_host_input(fl_value_get_bool(args));
    if (handle > 0) native_inputs_.insert(handle);
    return success_int(handle);
  } else if (strcmp(method, "inspectNativeHostPointerUp") == 0) {
    bool ok = true;
    const int handle = get_int_arg(args, "handle", &ok);
    auto* request = ok ? fl_value_lookup_string(args, "editFocusRequestId") : nullptr;
    if (request && fl_value_get_type(request) == FL_VALUE_TYPE_INT &&
        native_inputs_.count(handle) && linux_host_input_exists(handle)) {
      inspect_focus(fl_value_get_int(request));
    }
    return success_null();
  } else if (strcmp(method, "getMonitorCount") == 0) {
    const auto monitors = linux_monitors();
    return monitors.empty() ? linux_display_error()
                            : success_int(static_cast<int>(monitors.size()));
  } else if (strcmp(method, "KeyPress") == 0) {
    response = perform_key_event(args);
  } else if (strcmp(method, "mouseMoveR") == 0) {
    response = perform_mouse_move_relative(args);
  } else if (strcmp(method, "mouseMoveA") == 0) {
    response = perform_mouse_move_absolute(gamescope_pointer.get(), args);
  } else if (strcmp(method, "mousePress") == 0) {
    response = perform_mouse_button(args);
    bool ok = true;
    const int button = get_int_arg(args, "buttonId", &ok);
    const bool down = get_bool_arg(args, "isDown", &ok);
    auto* request =
        ok ? fl_value_lookup_string(args, "editFocusRequestId") : nullptr;
    if (ok && button == 1 && !down && request &&
        fl_value_get_type(request) == FL_VALUE_TYPE_INT &&
        FL_IS_METHOD_SUCCESS_RESPONSE(response)) {
      inspect_focus(fl_value_get_int(request));
    }
  } else if (strcmp(method, "mouseScroll") == 0) {
    response = perform_mouse_scroll(args);
  } else if (strcmp(method, "clearAllPressedEvents") == 0) {
    response = clear_all_pressed_events();
  }
  return response;
}
