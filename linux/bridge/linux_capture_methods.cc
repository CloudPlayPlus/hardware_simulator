#include <dlfcn.h>

#include "../display/linux_display.h"
#include "../input/linux_host_input.h"
#include "linux_method_helpers.h"
#include "linux_session.h"

using namespace linux_methods;

LinuxSession::LinuxSession(FlMethodChannel* channel, FlView* view)
    : binding_(std::make_shared<LinuxChannelBinding>()) {
  binding_->channel = channel;
  if (LinuxGamescopePointer::in_session())
    gamescope_pointer = std::make_unique<LinuxGamescopePointer>();
  if (!view) return;
  immersive_input = std::make_unique<LinuxImmersiveInput>(GTK_WIDGET(view));
  auto weak = callbacks();
  pointer_capture = std::make_unique<LinuxPointerCapture>(
      GTK_WIDGET(view),
      [weak](int64_t generation, bool locked, const char* reason) {
        auto plugin = weak.lock();
        if (!plugin || !plugin->channel) return;
        if (!locked) plugin->relative_sender = 0;
        g_autoptr(FlValue) args = fl_value_new_map();
        fl_value_set_string_take(args, "generation",
                                 fl_value_new_int(generation));
        fl_value_set_string_take(args, "locked", fl_value_new_bool(locked));
        fl_value_set_string_take(args, "reason", fl_value_new_string(reason));
        fl_method_channel_invoke_method(plugin->channel,
                                        "onLinuxPointerCapture", args, nullptr,
                                        nullptr, nullptr);
      },
      [weak](int64_t generation, double dx, double dy) {
        auto plugin = weak.lock();
        if (!plugin || !plugin->channel) return;
        if (plugin->relative_sender && plugin->send_relative) {
          plugin->send_relative(plugin->relative_sender, dx, dy);
          return;  // 无效/关闭也丢弃，不回流 Dart 重发。
        }
        g_autoptr(FlValue) args = fl_value_new_map();
        fl_value_set_string_take(args, "generation",
                                 fl_value_new_int(generation));
        fl_value_set_string_take(args, "dx", fl_value_new_float(dx));
        fl_value_set_string_take(args, "dy", fl_value_new_float(dy));
        fl_method_channel_invoke_method(plugin->channel, "onLinuxPointerMotion",
                                        args, nullptr, nullptr, nullptr);
      });
}

LinuxSession::~LinuxSession() {
  for (int handle : native_inputs_) cpp_host_disconnect_v1(handle);
  // Invalidate outgoing calls before capture destruction can signal unlock.
  binding_->channel = nullptr;
  binding_.reset();
  immersive_input.reset();
  pointer_capture.reset();
}

void LinuxSession::inspect_focus(int64_t request) {
  int x, y;
  if (!linux_pointer_position(&x, &y)) return;
  auto weak = callbacks();
  edit_focus.inspect(
      request, x, y, [weak](int64_t id, bool active, bool secure) {
        auto binding = weak.lock();
        if (!binding || !binding->channel) return;
        g_autoptr(FlValue) message = fl_value_new_map();
        fl_value_set_string_take(message, "active", fl_value_new_bool(active));
        fl_value_set_string_take(
            message, "secure",
            active ? fl_value_new_bool(secure) : fl_value_new_null());
        fl_value_set_string_take(message, "editFocusRequestId",
                                 fl_value_new_int(id));
        fl_method_channel_invoke_method(binding->channel, "onTextInputDecision",
                                        message, nullptr, nullptr, nullptr);
      });
}

FlMethodResponse* LinuxSession::capture(const char* method, FlValue* args) {
  FlMethodResponse* response = nullptr;
  if (strcmp(method, "startTextInputDecisionCapture") == 0) {
    response = success_bool(edit_focus.start());
  } else if (strcmp(method, "stopTextInputDecisionCapture") == 0) {
    edit_focus.stop();
    response = success_null();
  } else if (strcmp(method, "isLinuxEditFocusAvailable") == 0) {
    response = success_bool(edit_focus.available());
  } else if (strcmp(method, "putImmersiveModeEnabled") == 0) {
    bool ok = true;
    const bool enabled = get_bool_arg(args, "enabled", &ok);
    response = !ok ? bad_args("enabled must be a boolean")
                   : success_bool(immersive_input &&
                                  immersive_input->set_enabled(enabled));
  } else if (strcmp(method, "isLinuxPointerCaptureSupported") == 0) {
    response = success_bool(pointer_capture && pointer_capture->supported());
  } else if (strcmp(method, "lockCursor") == 0) {
    auto* id = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                   ? fl_value_lookup_string(args, "generation")
                   : nullptr;
    if (!id || fl_value_get_type(id) != FL_VALUE_TYPE_INT || !pointer_capture) {
      response = bad_args("Linux capture requires a generation and a view");
    } else {
      auto* sender_value = fl_value_lookup_string(args, "relativeSender");
      const uint64_t sender =
          sender_value && fl_value_get_type(sender_value) == FL_VALUE_TYPE_INT
              ? fl_value_get_int(sender_value)
              : 0;
      auto valid = reinterpret_cast<bool (*)(uint64_t)>(
          dlsym(RTLD_DEFAULT, "cpp_locked_cursor_valid_v1"));
      auto send = reinterpret_cast<bool (*)(uint64_t, double, double)>(
          dlsym(RTLD_DEFAULT, "cpp_locked_cursor_move_v1"));
      if (sender && (!valid || !send || !valid(sender))) {
        // Dart 已切到新 generation；失败也必须释放无法再被旧 id 解锁的捕获。
        pointer_capture->unlock("invalid_sender");
        binding_->relative_sender = 0;
        response = bad_args("Native relative sender is unavailable");
      } else {
        const auto error = pointer_capture->lock(fl_value_get_int(id));
        if (error.empty()) {
          binding_->relative_sender = sender;
          binding_->send_relative = send;
        }
        response = error.empty()
                       ? success_null()
                       : FL_METHOD_RESPONSE(fl_method_error_response_new(
                             "POINTER_CAPTURE_FAILED", error.c_str(), nullptr));
      }
    }
  } else if (strcmp(method, "unlockCursorAndReseed") == 0) {
    auto* id = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                   ? fl_value_lookup_string(args, "generation")
                   : nullptr;
    auto* x = id ? fl_value_lookup_string(args, "x") : nullptr;
    auto* y = id ? fl_value_lookup_string(args, "y") : nullptr;
    if (!id || fl_value_get_type(id) != FL_VALUE_TYPE_INT || !x ||
        fl_value_get_type(x) != FL_VALUE_TYPE_FLOAT || !y ||
        fl_value_get_type(y) != FL_VALUE_TYPE_FLOAT) {
      response = bad_args("Linux reseed requires generation and position");
    } else {
      if (pointer_capture)
        pointer_capture->unlock_and_reseed_generation(
            fl_value_get_int(id), fl_value_get_float(x), fl_value_get_float(y));
      response = success_null();
    }
  } else if (strcmp(method, "unlockCursor") == 0) {
    auto* id = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                   ? fl_value_lookup_string(args, "generation")
                   : nullptr;
    if (pointer_capture && id && fl_value_get_type(id) == FL_VALUE_TYPE_INT)
      pointer_capture->unlock_generation(fl_value_get_int(id));
    response = success_null();
  } else if (strcmp(method, "mouseMoveToWindowPosition") == 0) {
    response = success_null();
  }
  return response;
}
