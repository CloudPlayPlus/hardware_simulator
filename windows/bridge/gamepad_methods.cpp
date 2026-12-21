#include "../hardware_simulator_plugin.h"
#include "../gamepad/gamecontroller_manager.h"

namespace hardware_simulator {

bool HardwareSimulatorPlugin::HandleGamepad(const Call& method_call, Reply& result) {
  const auto* args = std::get_if<flutter::EncodableMap>(method_call.arguments());
  if (method_call.method_name() == "subscribeGamepadRumble") {
    if (!args) {
      result->Error("rumble_unavailable", "Missing gamepad feedback arguments");
      return true;
    }
    if (!rumble_proc_id_) {
      auto* view = registrar_ ? registrar_->GetView() : nullptr;
      const auto window = view ? view->GetNativeWindow() : nullptr;
      if (!window) {
        result->Error("rumble_unavailable", "No window for gamepad feedback");
        return true;
      }
      rumble_message_id_ = RegisterWindowMessageW(L"CloudPlayPlus.GamepadRumble");
      rumble_window_ = GetAncestor(window, GA_ROOT);
      if (!rumble_message_id_ || !rumble_window_) {
        result->Error("rumble_unavailable", "Unable to initialize gamepad feedback window");
        return true;
      }
      rumble_proc_id_ = registrar_->RegisterTopLevelWindowProcDelegate(
          [this](HWND hwnd, UINT message, WPARAM cookie, LPARAM motors) -> std::optional<LRESULT> {
            if (hwnd != rumble_window_ || message != rumble_message_id_) return std::nullopt;
            int id = 0;
            int token = 0;
            if (!GameControllerManager::ResolveRumble(reinterpret_cast<uintptr_t>(this), cookie, id, token))
              return std::nullopt;
            if (!CanSendToFlutter()) return 0;
            flutter::EncodableMap event;
            event[flutter::EncodableValue("id")] = flutter::EncodableValue(id);
            event[flutter::EncodableValue("token")] = flutter::EncodableValue(static_cast<int64_t>(token));
            event[flutter::EncodableValue("low")] = flutter::EncodableValue(static_cast<int>(((motors >> 8) & 255) * 257));
            event[flutter::EncodableValue("high")] = flutter::EncodableValue(static_cast<int>((motors & 255) * 257));
            channel_->InvokeMethod("onGamepadRumble", std::make_unique<flutter::EncodableValue>(event));
            return 0;
          });
    }
    const auto id = args->find(flutter::EncodableValue("id"));
    const auto token = args->find(flutter::EncodableValue("token"));
    if (id == args->end() || token == args->end() ||
        !std::holds_alternative<int32_t>(id->second) || !std::holds_alternative<int32_t>(token->second) ||
        !GameControllerManager::SubscribeRumble(std::get<int32_t>(id->second), std::get<int32_t>(token->second), rumble_window_, rumble_message_id_, reinterpret_cast<uintptr_t>(this))) {
      result->Error("rumble_unavailable", "Unable to subscribe to virtual gamepad feedback");
    } else result->Success();
  } else if (method_call.method_name().compare("createGameController") == 0) {
        int hr = GameControllerManager::CreateGameController();
        result->Success(flutter::EncodableValue(hr));
  } else if (method_call.method_name().compare("removeGameController") == 0) {
        auto id = static_cast<int>(std::get<int>((args->find(flutter::EncodableValue("id")))->second));
        int hr = GameControllerManager::RemoveGameController(id);
        result->Success(flutter::EncodableValue(hr));
  } else if (method_call.method_name().compare("doControlAction") == 0) {
    if (args) {
        auto id_iter = args->find(flutter::EncodableValue("id"));
        auto action_iter = args->find(flutter::EncodableValue("action"));

        if (id_iter != args->end() && action_iter != args->end() &&
            std::holds_alternative<int>(id_iter->second) &&
            std::holds_alternative<std::string>(action_iter->second)) {

            int id = std::get<int>(id_iter->second);
            std::string action = std::get<std::string>(action_iter->second);

            GameControllerManager::DoControllerAction(id, action);
            result->Success(flutter::EncodableValue());
        } else {
            result->Error("InvalidArguments", "Missing or invalid arguments for doControlAction");
        }
    } else {
        result->Error("NullArguments", "Arguments are null for doControlAction");
    }
  } else {
    return false;
  }
  return true;
}

}  // namespace hardware_simulator
