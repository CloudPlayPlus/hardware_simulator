#include "../hardware_simulator_plugin.h"
#include "../cursor/cursor_monitor.h"

namespace hardware_simulator {

bool HardwareSimulatorPlugin::HandleObservers(const Call& method_call, Reply& result) {
  const auto* args = std::get_if<flutter::EncodableMap>(method_call.arguments());
  if (method_call.method_name().compare("hookCursorImage") == 0) {
        auto callbackID = static_cast<int>(std::get<int>((args->find(flutter::EncodableValue("callbackID")))->second));
        auto hookAll = static_cast<bool>(std::get<bool>((args->find(flutter::EncodableValue("hookAll")))->second));
        const int native_id = cursor_image_ids_.Bind(callbackID);
        CursorMonitor::startHook([this, callbackID, alive = std::weak_ptr<int>(lifetime_)](int message, int msg_info, const std::vector<uint8_t>& cursorImage) {
            if (alive.expired()) return;
            flutter::EncodableMap encoded_message;
            encoded_message[flutter::EncodableValue("callbackID")] = flutter::EncodableValue(callbackID);
            encoded_message[flutter::EncodableValue("message")] = flutter::EncodableValue(message);
            encoded_message[flutter::EncodableValue("msg_info")] = flutter::EncodableValue(msg_info);
            encoded_message[flutter::EncodableValue("cursorImage")] = flutter::EncodableValue(std::vector<uint8_t>(cursorImage.begin(), cursorImage.end()));
            if (CanSendToFlutter()) {
                channel_->InvokeMethod("onCursorImageMessage",
                    std::make_unique<flutter::EncodableValue>(encoded_message));
            }
        }, native_id, hookAll, cursor_source_device_pixel_ratio_);
        result->Success();
  } else if (method_call.method_name().compare("unhookCursorImage") == 0) {
        auto callbackID = static_cast<int>(std::get<int>((args->find(flutter::EncodableValue("callbackID")))->second));
        cursor_image_ids_.RemoveOne(callbackID, CursorMonitor::endHook);
        result->Success();
  } else if (method_call.method_name().compare("hookCursorPosition") == 0) {
        auto callbackID = static_cast<int>(std::get<int>((args->find(flutter::EncodableValue("callbackID")))->second));
        const int native_id = cursor_position_ids_.Bind(callbackID);
        CursorMonitor::startPositionHook([this, callbackID, alive = std::weak_ptr<int>(lifetime_)](int message, int screenId, double xPercent, double yPercent) {
            if (alive.expired()) return;
            flutter::EncodableMap encoded_message;
            encoded_message[flutter::EncodableValue("callbackID")] = flutter::EncodableValue(callbackID);
            encoded_message[flutter::EncodableValue("message")] = flutter::EncodableValue(message);
            encoded_message[flutter::EncodableValue("screenId")] = flutter::EncodableValue(screenId);
            encoded_message[flutter::EncodableValue("xPercent")] = flutter::EncodableValue(xPercent);
            encoded_message[flutter::EncodableValue("yPercent")] = flutter::EncodableValue(yPercent);
            if (CanSendToFlutter()) {
                channel_->InvokeMethod("onCursorPositionMessage",
                    std::make_unique<flutter::EncodableValue>(encoded_message));
            }
        }, native_id);
        result->Success();
  } else if (method_call.method_name().compare("unhookCursorPosition") == 0) {
        auto callbackID = static_cast<int>(std::get<int>((args->find(flutter::EncodableValue("callbackID")))->second));
        cursor_position_ids_.RemoveOne(callbackID, CursorMonitor::endPositionHook);
        result->Success();
  } else if (method_call.method_name().compare("addDisplayCountChangedCallback") == 0) {
        auto callbackID = static_cast<int>(std::get<int>((args->find(flutter::EncodableValue("callbackID")))->second));
        const int native_id = display_callback_ids_.Bind(callbackID);
        addDisplayCountChangedCallback([this, callbackID, alive = std::weak_ptr<int>(lifetime_)](int displayCount) {
            if (alive.expired()) return;
            flutter::EncodableMap encoded_message;
            encoded_message[flutter::EncodableValue("callbackID")] = flutter::EncodableValue(callbackID);
            encoded_message[flutter::EncodableValue("displayCount")] = flutter::EncodableValue(displayCount);
            if (CanSendToFlutter()) {
                channel_->InvokeMethod("onDisplayCountChanged",
                    std::make_unique<flutter::EncodableValue>(encoded_message));
            }
        }, native_id);
        result->Success();
  } else if (method_call.method_name().compare("removeDisplayCountChangedCallback") == 0) {
        auto callbackID = static_cast<int>(std::get<int>((args->find(flutter::EncodableValue("callbackID")))->second));
        display_callback_ids_.RemoveOne(callbackID, removeDisplayCountChangedCallback);
        result->Success();
  } else {
    return false;
  }
  return true;
}
// Display count change callback management
void HardwareSimulatorPlugin::addDisplayCountChangedCallback(std::function<void(int)> callback, int callbackId) {
    std::lock_guard<std::mutex> lock(display_count_callbacks_mutex_);
    display_count_callbacks_[callbackId] = callback;
}

void HardwareSimulatorPlugin::removeDisplayCountChangedCallback(int callbackId) {
    std::lock_guard<std::mutex> lock(display_count_callbacks_mutex_);
    display_count_callbacks_.erase(callbackId);
}


void HardwareSimulatorPlugin::notifyDisplayCountChanged(int displayCount) {
    std::map<int, std::function<void(int)>> callbacks;
    {
        std::lock_guard<std::mutex> lock(display_count_callbacks_mutex_);
        callbacks = display_count_callbacks_;
    }
    for (const auto& entry : callbacks) entry.second(displayCount);
}

}  // namespace hardware_simulator
