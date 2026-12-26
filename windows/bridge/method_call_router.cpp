#include "../hardware_simulator_plugin.h"
#include "../input/win_input_runtime.h"
#include "../input/input_dispatcher.h"
#include "../input/mouse_move_timing.h"
#include "../capture/windows_editing_event_monitor.h"
#include "../input/windows_text_input_injector.h"

namespace hardware_simulator {

namespace {
flutter::EncodableValue MouseTimingReply(const MouseMoveTiming& timing) {
  using Value = flutter::EncodableValue;
  const auto total_us = MouseMoveTiming::NowUs() - timing.native_us;
  return Value(flutter::EncodableMap{
      {Value("nativeUs"), Value(timing.native_us)},
      {Value("totalUs"), Value(total_us)},
      {Value("mapUs"), Value(timing.map_us)},
      {Value("serviceUs"), Value(timing.service_us)},
      {Value("sendUs"), Value(timing.send_us)},
      {Value("retryUs"), Value(timing.retry_us)},
      {Value("sampleUs"), Value(timing.sample_us)},
      {Value("route"), Value(timing.route)},
      {Value("attempts"), Value(timing.attempts)},
      {Value("error"), Value(static_cast<std::int64_t>(timing.error))},
  });
}
}  // namespace

void HardwareSimulatorPlugin::HandleMethodCall(const Call& call, Reply result) {
  if (HandleInput(call, result) || HandleObservers(call, result) ||
      HandleGamepad(call, result) || HandleDisplay(call, result) ||
      HandleSystem(call, result)) return;
  result->NotImplemented();
}

std::optional<std::int64_t> ReadOptionalInt64(
    const flutter::EncodableMap* args,
    const char* key) {
  if (args == nullptr) {
    return std::nullopt;
  }
  const auto iterator = args->find(flutter::EncodableValue(key));
  if (iterator == args->end()) {
    return std::nullopt;
  }
  if (const auto value = std::get_if<std::int32_t>(&iterator->second)) {
    return static_cast<std::int64_t>(*value);
  }
  if (const auto value = std::get_if<std::int64_t>(&iterator->second)) {
    return *value;
  }
  return std::nullopt;
}

bool HardwareSimulatorPlugin::HandleInput(const Call& method_call, Reply& result) {
  const auto* args = std::get_if<flutter::EncodableMap>(method_call.arguments());
  if (method_call.method_name() == "openSharedHostInput") {
    // 独立入口，旧插件不得把 RemoteApp 误当成普通桌面绑定。
    const auto* options = std::get_if<flutter::EncodableList>(method_call.arguments());
    if (!options || options->size() != 3) {
      result->Error("invalid_input", "Invalid host input options");
      return true;
    }
    const auto* pair = std::get_if<std::string>(&options->at(0));
    const auto* only = std::get_if<bool>(&options->at(1));
    const auto* merge = std::get_if<bool>(&options->at(2));
    if (!pair || pair->empty() || !only || !merge) {
      result->Error("invalid_input", "Missing host input options");
      return true;
    }
    result->Success(flutter::EncodableValue(native_host_input_.Open(*merge, *pair, *only)));
  } else if (method_call.method_name() == "openNativeHostInput") {
    const auto coalesce = std::get_if<bool>(method_call.arguments());
    result->Success(flutter::EncodableValue(native_host_input_.Open(!coalesce || *coalesce)));
  } else if (method_call.method_name() == "inspectNativeHostPointerUp") {
    if (windows_editing_event_monitor_) {
      windows_editing_event_monitor_->InspectAfterRemotePointerUp(
          ReadOptionalInt64(args, "editFocusRequestId"));
    }
    result->Success();
  } else if (method_call.method_name().compare(
                 "startTextInputDecisionCapture") == 0 ||
             method_call.method_name().compare(
                 "startWindowsTextInputDecisionCapture") == 0) {
    result->Success(
        flutter::EncodableValue(StartWindowsEditingEventMonitor()));
  } else if (method_call.method_name().compare(
                 "stopTextInputDecisionCapture") == 0 ||
             method_call.method_name().compare(
                 "stopWindowsTextInputDecisionCapture") == 0) {
    StopWindowsEditingEventMonitor();
    result->Success();
  } else if (method_call.method_name().compare("KeyPress") == 0) {
        auto keyCode = (args->find(flutter::EncodableValue("code")))->second;
        auto isDown = (args->find(flutter::EncodableValue("isDown")))->second;
        runtime_->performKeyEvent(static_cast<uint16_t>(std::get<int>((keyCode))), static_cast<bool>(std::get<bool>((isDown))));
        result->Success();
  } else if (method_call.method_name().compare("performTextInput") == 0) {
        if (!args) {
          result->Error("INVALID_TEXT", "Missing text input arguments");
          return true;
        }
        const auto text_iter = args->find(flutter::EncodableValue("text"));
        if (text_iter == args->end() ||
            !std::holds_alternative<std::string>(text_iter->second)) {
          result->Error("INVALID_TEXT", "Text input must be a string");
          return true;
        }
        std::vector<INPUT> inputs;
        if (!BuildWindowsUnicodeTextInputs(
                std::get<std::string>(text_iter->second), &inputs)) {
          result->Error("INVALID_TEXT", "Text input is invalid or too long");
          return true;
        }
        for (auto& input : inputs) {
          send_input(input);
        }
        result->Success();
  } else if (method_call.method_name().compare("mouseMoveR") == 0) {
        auto deltax = (args->find(flutter::EncodableValue("x")))->second;
        auto deltay = (args->find(flutter::EncodableValue("y")))->second;
        performMouseMoveRelative(static_cast<double>(std::get<double>((deltax))), static_cast<double>(std::get<double>((deltay))));
        result->Success();
  } else if (method_call.method_name().compare("mouseMoveA") == 0) {
    using Value = flutter::EncodableValue;
    const auto enabled = [args](const char* key) {
      const auto it = args->find(Value(key));
      if (it == args->end()) return false;
      const bool* opt_in = std::get_if<bool>(&it->second);
      return opt_in && *opt_in;
    };
    const bool trace_mapping = enabled("traceMapping");
    std::optional<MouseMoveTiming> timing;
    if (trace_mapping && enabled("traceTiming")) timing.emplace();
    performMouseMoveAbsl(std::get<double>(args->at(Value("x"))),
                         std::get<double>(args->at(Value("y"))),
                         std::get<int>(args->at(Value("screenId"))),
                         trace_mapping, timing ? &*timing : nullptr);
    if (timing) {
      result->Success(MouseTimingReply(*timing));
    } else {
      result->Success();
    }
  } else if (method_call.method_name().compare("mouseMoveToWindowPosition") == 0) {
        auto percentx = (args->find(flutter::EncodableValue("x")))->second;
        auto percenty = (args->find(flutter::EncodableValue("y")))->second;
        performMouseMoveToWindowPosition(static_cast<double>(std::get<double>((percentx))), static_cast<double>(std::get<double>((percenty))));
        result->Success();
  } else if (method_call.method_name().compare("mousePress") == 0) {
        auto buttonid = (args->find(flutter::EncodableValue("buttonId")))->second;
        auto isDown = (args->find(flutter::EncodableValue("isDown")))->second;
        const int button = static_cast<int>(std::get<int>(buttonid));
        const bool is_down = static_cast<bool>(std::get<bool>(isDown));
        const auto edit_focus_request_id =
            ReadOptionalInt64(args, "editFocusRequestId");
        performMouseButton(button, !is_down);
        if (button == 1 && !is_down && windows_editing_event_monitor_) {
          windows_editing_event_monitor_->InspectAfterRemotePointerUp(
              edit_focus_request_id);
        }
        result->Success();
  } else if (method_call.method_name().compare("mouseScroll") == 0) {
        auto dx = (args->find(flutter::EncodableValue("dx")))->second;
        auto dy = (args->find(flutter::EncodableValue("dy")))->second;
        performMouseScroll(
            std::get<double>(dx),
            std::get<double>(dy));
        result->Success();
  } else if (method_call.method_name().compare("trackpadScroll") == 0) {
        auto dx = (args->find(flutter::EncodableValue("dx")))->second;
        auto dy = (args->find(flutter::EncodableValue("dy")))->second;
        performTrackpadScroll(
            std::get<double>(dx),
            std::get<double>(dy));
        result->Success();
  } else if (method_call.method_name().compare("touchEvent") == 0) {
        auto screenId = (args->find(flutter::EncodableValue("screenId")))->second;
        auto x = (args->find(flutter::EncodableValue("x")))->second;
        auto y = (args->find(flutter::EncodableValue("y")))->second;
        auto touchId = (args->find(flutter::EncodableValue("touchId")))->second;
        auto isDown = (args->find(flutter::EncodableValue("isDown")))->second;
        const int screen_id = static_cast<int>(std::get<int>((screenId)));
        const double x_value = static_cast<double>(std::get<double>((x)));
        const double y_value = static_cast<double>(std::get<double>((y)));
        const bool is_down = static_cast<bool>(std::get<bool>((isDown)));
        runtime_->pointers.performTouchEvent(
            screen_id,
            x_value,
            y_value,
            static_cast<uint32_t>(std::get<int>((touchId))),
            is_down
        );
        const auto inspection_point =
            PointerPointForScreen(screen_id, x_value, y_value);
        if (!is_down && windows_editing_event_monitor_ &&
            inspection_point.has_value()) {
          windows_editing_event_monitor_->InspectAfterRemotePointerUp(
              ReadOptionalInt64(args, "editFocusRequestId"),
              inspection_point);
        }
        result->Success();
  } else if (method_call.method_name().compare("touchMove") == 0) {
        auto screenId = (args->find(flutter::EncodableValue("screenId")))->second;
        auto x = (args->find(flutter::EncodableValue("x")))->second;
        auto y = (args->find(flutter::EncodableValue("y")))->second;
        auto touchId = (args->find(flutter::EncodableValue("touchId")))->second;
        runtime_->pointers.performTouchMove(
            static_cast<int>(std::get<int>((screenId))),
            static_cast<double>(std::get<double>((x))),
            static_cast<double>(std::get<double>((y))),
            static_cast<uint32_t>(std::get<int>((touchId)))
        );
        result->Success();
  } else if (method_call.method_name().compare("penEvent") == 0) {
        auto screenId = (args->find(flutter::EncodableValue("screenId")))->second;
        auto x = (args->find(flutter::EncodableValue("x")))->second;
        auto y = (args->find(flutter::EncodableValue("y")))->second;
        auto isDown = (args->find(flutter::EncodableValue("isDown")))->second;
        auto hasButton = (args->find(flutter::EncodableValue("hasButton")))->second;
        auto pressure = (args->find(flutter::EncodableValue("pressure")))->second;
        auto rotation = (args->find(flutter::EncodableValue("rotation")))->second;
        auto tilt = (args->find(flutter::EncodableValue("tilt")))->second;
        const int screen_id = static_cast<int>(std::get<int>((screenId)));
        const double x_value = static_cast<double>(std::get<double>((x)));
        const double y_value = static_cast<double>(std::get<double>((y)));
        const bool is_down = static_cast<bool>(std::get<bool>((isDown)));
        runtime_->pointers.performPenEvent(
            screen_id,
            x_value,
            y_value,
            is_down,
            static_cast<bool>(std::get<bool>((hasButton))),
            static_cast<double>(std::get<double>((pressure))),
            static_cast<double>(std::get<double>((rotation))),
            static_cast<double>(std::get<double>((tilt)))
        );
        const auto inspection_point =
            PointerPointForScreen(screen_id, x_value, y_value);
        if (!is_down && windows_editing_event_monitor_ &&
            inspection_point.has_value()) {
          windows_editing_event_monitor_->InspectAfterRemotePointerUp(
              ReadOptionalInt64(args, "editFocusRequestId"),
              inspection_point);
        }
        result->Success();
  } else if (method_call.method_name().compare("penMove") == 0) {
        auto screenId = (args->find(flutter::EncodableValue("screenId")))->second;
        auto x = (args->find(flutter::EncodableValue("x")))->second;
        auto y = (args->find(flutter::EncodableValue("y")))->second;
        auto hasButton = (args->find(flutter::EncodableValue("hasButton")))->second;
        auto pressure = (args->find(flutter::EncodableValue("pressure")))->second;
        auto rotation = (args->find(flutter::EncodableValue("rotation")))->second;
        auto tilt = (args->find(flutter::EncodableValue("tilt")))->second;
        runtime_->pointers.performPenMove(
            static_cast<int>(std::get<int>((screenId))),
            static_cast<double>(std::get<double>((x))),
            static_cast<double>(std::get<double>((y))),
            static_cast<bool>(std::get<bool>((hasButton))),
            static_cast<double>(std::get<double>((pressure))),
            static_cast<double>(std::get<double>((rotation))),
            static_cast<double>(std::get<double>((tilt)))
        );
        result->Success();
  } else if (method_call.method_name().compare("penHover") == 0) {
        auto screenId = (args->find(flutter::EncodableValue("screenId")))->second;
        auto x = (args->find(flutter::EncodableValue("x")))->second;
        auto y = (args->find(flutter::EncodableValue("y")))->second;
        runtime_->pointers.performPenHover(
            static_cast<int>(std::get<int>((screenId))),
            static_cast<double>(std::get<double>((x))),
            static_cast<double>(std::get<double>((y)))
        );
        result->Success();
  } else if (method_call.method_name().compare("clearAllPressedEvents") == 0) {
        runtime_->clearAllPressedEvents();
        result->Success();
  } else {
    return false;
  }
  return true;
}

}  // namespace hardware_simulator
