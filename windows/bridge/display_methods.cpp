#include "../hardware_simulator_plugin.h"
#include "pending_replies.h"
#include "../display/virtual_display_control.h"
#include "../service/desktop_service_input_client.h"
#include "../cpp_log_shim.h"
#include "../service/service_command_result.h"
#if defined(CLOUDPLAYPLUS_SERVICE_CONSOLE_RECOVERY)
#include "unattended_runtime.h"
#endif
#pragma warning(disable:4244)

namespace hardware_simulator {

bool setPrimaryDisplay(int displayIndex) {
    // Use ChangeDisplaySettingsEx method
    DEVMODE devMode = {};
    devMode.dmSize = sizeof(DEVMODE);

    // Get display device information
    DISPLAY_DEVICE displayDevice = {};
    displayDevice.cb = sizeof(DISPLAY_DEVICE);

    if (!EnumDisplayDevices(nullptr, displayIndex, &displayDevice, 0)) {
        return false;
    }

    // Get current display mode
    if (!EnumDisplaySettings(displayDevice.DeviceName, ENUM_CURRENT_SETTINGS, &devMode)) {
        return false;
    }

    // Set as primary display
    devMode.dmFields = DM_POSITION;
    devMode.dmPosition.x = 0;
    devMode.dmPosition.y = 0;

    // Apply settings
    LONG result = ChangeDisplaySettingsEx(displayDevice.DeviceName,
                                        &devMode,
                                        nullptr,
                                        CDS_SET_PRIMARY | CDS_UPDATEREGISTRY,
                                        nullptr);

    return (result == DISP_CHANGE_SUCCESSFUL);
}

bool HardwareSimulatorPlugin::HandleDisplay(const Call& method_call, Reply& result) {
  const auto* args = std::get_if<flutter::EncodableMap>(method_call.arguments());
  if (method_call.method_name().compare("setPrimaryDisplay") == 0) {
        auto displayIndex = static_cast<int>(std::get<int>((args->find(flutter::EncodableValue("displayIndex")))->second));
        bool success = setPrimaryDisplay(displayIndex);
        result->Success(flutter::EncodableValue(success));
  } else if (method_call.method_name().compare("ensureConsoleForDisplay") == 0) {
    pending_replies_->Run(std::move(result), VirtualDisplayControl::EnsureConsoleForDisplay);
  } else if (method_call.method_name().compare("recoverFailedParsecVdd") == 0) {
    // 服务内核实唯一 Parsec / Code 43；后台等待不阻塞 Flutter 输入线程。
    pending_replies_->Run(std::move(result), [] {
      bool recovered = false;
#if defined(CLOUDPLAYPLUS_SERVICE_CONSOLE_RECOVERY)
      try {
        cloudplayplus::unattended::SendCommand(cloudplayplus::unattended::Command::recover_parsec);
        CPPLOG_INFO("VDD_RECOVERY", "Parsec Code 43 recovery succeeded; retrying initialization");
        recovered = true;
      } catch (const cloudplayplus::unattended::Error& failure) {
        CPPLOG_WARN("VDD_RECOVERY", "Parsec recovery rejected/failed error=%lu", failure.code);
      }
#endif
      return recovered;
    });
  } else if (method_call.method_name().compare("initParsecVdd") == 0) {
    // Runs synchronously on the platform thread: Initialize() mutates the
    // shared VDD state (initialized_/vdd_handle_/displays_), which has no lock
    // and relies on method calls being serialized on the platform thread.
    // Moving it to a worker thread would race concurrent displays_ access.
    if (!VirtualDisplayControl::IsInitialized()) {
      const char* failure = nullptr;
      if (VirtualDisplayControl::Initialize(&failure)) {
        result->Success(flutter::EncodableValue(true));
      } else {
        result->Error("INIT_FAILED", "Failed to initialize ParsecVdd",
                      flutter::EncodableValue(failure ? failure : "virtual_display_unavailable"));
      }
    } else {
      result->Success(flutter::EncodableValue(true));
    }
  } else if (method_call.method_name().compare("createDisplay") == 0) {
     // Runs synchronously on the platform thread: AddDisplay() rebuilds the
     // shared displays_ vector (unlocked); serialization on the platform thread
     // is what keeps it race-free. Do NOT move to a worker thread.
     if (VirtualDisplayControl::IsInitialized()) {
         const auto exclusive = args->find(flutter::EncodableValue("exclusive"));
         const bool is_exclusive = exclusive != args->end() &&
             std::get_if<bool>(&exclusive->second) && std::get<bool>(exclusive->second);
         VirtualDisplay::DisplayConfig requested;
         const auto configs = args->find(flutter::EncodableValue("configs"));
         if (is_exclusive && configs != args->end()) {
             // createDisplay 的第一项是本次串流请求的模式，后续项为备用模式。
             const auto* list = std::get_if<flutter::EncodableList>(&configs->second);
             const auto* first = list && !list->empty()
                 ? std::get_if<flutter::EncodableMap>(&list->front()) : nullptr;
             const auto width = ReadOptionalInt64(first, "width").value_or(0);
             const auto height = ReadOptionalInt64(first, "height").value_or(0);
             const auto hz = ReadOptionalInt64(first, "refreshRate").value_or(0);
             if (width > 0 && width <= INT_MAX && height > 0 && height <= INT_MAX &&
                 hz > 0 && hz <= INT_MAX) {
                 requested = {static_cast<int>(width), static_cast<int>(height), static_cast<int>(hz)};
             }
         }
         const char* failure = nullptr;
         int displayId = VirtualDisplayControl::AddDisplay(is_exclusive, requested, &failure);
         if (displayId >= 0) {
             result->Success(flutter::EncodableValue(displayId));
         } else {
             result->Error("CREATE_FAILED", "Failed to create display",
                           flutter::EncodableValue(failure ? failure : "virtual_display_create_failed"));
         }
     } else {
         result->Error("NOT_INITIALIZED", "Parsec not initialized");
     }
  } else if (method_call.method_name() == "removeDisplay" || method_call.method_name() == "finishWindowsExclusive") {
     auto displayId_iter = args->find(flutter::EncodableValue("displayUid"));
     if (displayId_iter == args->end()) {
         result->Error("MISSING_ARGUMENT", "Missing 'displayUid' argument");
         return true;
     }
     auto displayId = displayId_iter->second;
     if (VirtualDisplayControl::IsInitialized()) {
        const int uid = std::get<int>(displayId);
        const bool removed = method_call.method_name() == "finishWindowsExclusive"
            ? VirtualDisplayControl::FinishExclusiveDisplay(uid) : VirtualDisplayControl::RemoveDisplay(uid);
        result->Success(flutter::EncodableValue(removed));
     } else {
         result->Error("NOT_INITIALIZED", "Parsec not initialized");
     }
  } else if (method_call.method_name().compare("checkVddStatus") == 0) {
     bool status = VirtualDisplayControl::CheckVddStatus();
     result->Success(flutter::EncodableValue(status));
  } else if (method_call.method_name().compare("getAllDisplays") == 0) {
     int displayCount = VirtualDisplayControl::GetAllDisplays();
     // Winlogon 的拓扑变化不保证通知 Default 窗口；显式枚举必须同步输入缓存。
     // 此处不发回调，避免显示变化处理器再次刷新列表时递归通知。
     UpdateStaticMonitors(false);
     result->Success(flutter::EncodableValue(displayCount));
  } else if (method_call.method_name().compare("getDisplayList") == 0) {
     flutter::EncodableList displayList;
     auto displays = VirtualDisplayControl::GetDetailedDisplayList();

     for (const auto& display : displays) {
         flutter::EncodableMap displayMap;
         displayMap[flutter::EncodableValue("index")] = flutter::EncodableValue(display.index);
         displayMap[flutter::EncodableValue("width")] = flutter::EncodableValue(display.width);
         displayMap[flutter::EncodableValue("height")] = flutter::EncodableValue(display.height);
         displayMap[flutter::EncodableValue("refreshRate")] = flutter::EncodableValue(display.refresh_rate);
         displayMap[flutter::EncodableValue("active")] = flutter::EncodableValue(display.active);
         displayMap[flutter::EncodableValue("displayUid")] = flutter::EncodableValue(display.display_uid);
         displayMap[flutter::EncodableValue("rawScreenId")] = flutter::EncodableValue(display.raw_screen_id);
         displayMap[flutter::EncodableValue("deviceName")] = flutter::EncodableValue(display.device_name);
         displayMap[flutter::EncodableValue("displayName")] = flutter::EncodableValue(display.display_name);
         displayMap[flutter::EncodableValue("isVirtual")] = flutter::EncodableValue(display.is_virtual);
         displayMap[flutter::EncodableValue("orientation")] = flutter::EncodableValue(display.orientation);
         displayMap[flutter::EncodableValue("left")] = flutter::EncodableValue(display.left);
         displayMap[flutter::EncodableValue("top")] = flutter::EncodableValue(display.top);
         displayMap[flutter::EncodableValue("right")] = flutter::EncodableValue(display.right);
         displayMap[flutter::EncodableValue("bottom")] = flutter::EncodableValue(display.bottom);
         displayMap[flutter::EncodableValue("isPrimary")] = flutter::EncodableValue(display.is_primary);

         displayList.push_back(flutter::EncodableValue(displayMap));
     }

     result->Success(flutter::EncodableValue(displayList));
  } else if (method_call.method_name().compare("changeDisplaySettings") == 0) {
     // Change display settings
     const auto* arguments = std::get_if<flutter::EncodableMap>(method_call.arguments());
     if (!arguments) {
         result->Error("INVALID_ARGUMENTS", "Arguments must be a map");
         return true;
     }

     // Get display uid
     auto uid_it = arguments->find(flutter::EncodableValue("displayUid"));
     if (uid_it == arguments->end()) {
         result->Error("MISSING_ARGUMENT", "Missing 'displayUid' argument");
         return true;
     }
     int display_uid = std::get<int>(uid_it->second);

     // Get new configuration
     auto width_it = arguments->find(flutter::EncodableValue("width"));
     auto height_it = arguments->find(flutter::EncodableValue("height"));
     auto refresh_rate_it = arguments->find(flutter::EncodableValue("refreshRate"));

     if (width_it == arguments->end() || height_it == arguments->end() || refresh_rate_it == arguments->end()) {
         result->Error("MISSING_ARGUMENT", "Missing width, height, or refreshRate arguments");
         return true;
     }

     VirtualDisplay::DisplayConfig new_config;
     new_config.width = std::get<int>(width_it->second);
     new_config.height = std::get<int>(height_it->second);
     new_config.refresh_rate = std::get<int>(refresh_rate_it->second);

     bool success = VirtualDisplayControl::ChangeDisplaySettings(display_uid, new_config);
     result->Success(flutter::EncodableValue(success));
  } else if (method_call.method_name().compare("getDisplayConfigs") == 0) {
     auto display_uid_it = args->find(flutter::EncodableValue("displayUid"));
     if (display_uid_it == args->end()) {
         result->Error("MISSING_ARGUMENT", "Missing 'displayUid' argument");
         return true;
     }

     int display_uid = std::get<int>(display_uid_it->second);

     auto displays = VirtualDisplayControl::GetDetailedDisplayList();
     auto it = std::find_if(displays.begin(), displays.end(),
         [display_uid](const VirtualDisplayControl::DetailedDisplayInfo& display) {
             return display.display_uid == display_uid;
         });

     if (it == displays.end()) {
         result->Error("DISPLAY_NOT_FOUND", "Display not found");
         return true;
     }

     flutter::EncodableList configList;
     auto configs = VirtualDisplayControl::GetDisplayConfigs(display_uid);
     for (const auto& config : configs) {
         flutter::EncodableMap configMap;
         configMap[flutter::EncodableValue("width")] = flutter::EncodableValue(config.width);
         configMap[flutter::EncodableValue("height")] = flutter::EncodableValue(config.height);
         configMap[flutter::EncodableValue("refreshRate")] = flutter::EncodableValue(config.refresh_rate);
         configList.push_back(flutter::EncodableValue(configMap));
     }

     result->Success(flutter::EncodableValue(configList));
  } else if (method_call.method_name().compare("getCustomDisplayConfigs") == 0) {
     std::vector<VirtualDisplay::DisplayConfig> configs;
     if (!DesktopServiceInputClient::Instance().GetCustomDisplayConfigs(configs)) {
         configs = VirtualDisplayControl::GetCustomDisplayConfigs();
     }

     flutter::EncodableList configList;
     for (const auto& config : configs) {
         flutter::EncodableMap configMap;
         configMap[flutter::EncodableValue("width")] = flutter::EncodableValue(config.width);
         configMap[flutter::EncodableValue("height")] = flutter::EncodableValue(config.height);
         configMap[flutter::EncodableValue("refreshRate")] = flutter::EncodableValue(config.refresh_rate);
         configList.push_back(flutter::EncodableValue(configMap));
     }

     result->Success(flutter::EncodableValue(configList));
  } else if (method_call.method_name().compare("setCustomDisplayConfigs") == 0) {
     auto configs_it = args->find(flutter::EncodableValue("configs"));
     if (configs_it == args->end()) {
         result->Error("MISSING_ARGUMENT", "Missing 'configs' argument");
         return true;
     }

     auto configs_list = std::get<flutter::EncodableList>(configs_it->second);
     std::vector<VirtualDisplay::DisplayConfig> configs;

     for (const auto& item : configs_list) {
         auto config_map = std::get<flutter::EncodableMap>(item);

         auto width_it = config_map.find(flutter::EncodableValue("width"));
         auto height_it = config_map.find(flutter::EncodableValue("height"));
         auto refresh_rate_it = config_map.find(flutter::EncodableValue("refreshRate"));

         if (width_it != config_map.end() && height_it != config_map.end() && refresh_rate_it != config_map.end()) {
             VirtualDisplay::DisplayConfig config;
             config.width = std::get<int>(width_it->second);
             config.height = std::get<int>(height_it->second);
             config.refresh_rate = std::get<int>(refresh_rate_it->second);
             configs.push_back(config);
         }
     }

     bool success = false;
     if (!DesktopServiceInputClient::Instance().SetCustomDisplayConfigs(
             configs, success)) {
         success = VirtualDisplayControl::SetCustomDisplayConfigs(configs);
     }
     result->Success(flutter::EncodableValue(success));
  } else if (method_call.method_name().compare("setDisplayOrientation") == 0) {
     auto display_uid_it = args->find(flutter::EncodableValue("displayUid"));
     auto orientation_it = args->find(flutter::EncodableValue("orientation"));

     if (display_uid_it == args->end() || orientation_it == args->end()) {
         result->Error("MISSING_ARGUMENT", "Missing required arguments");
         return true;
     }

     int display_uid = std::get<int>(display_uid_it->second);
     int orientation = std::get<int>(orientation_it->second);

     bool success = VirtualDisplayControl::SetDisplayOrientation(display_uid,
                                                                  static_cast<VirtualDisplay::Orientation>(orientation));
     result->Success(flutter::EncodableValue(success));
  } else if (method_call.method_name().compare("getDisplayOrientation") == 0) {
     auto display_uid_it = args->find(flutter::EncodableValue("displayUid"));

     if (display_uid_it == args->end()) {
         result->Error("MISSING_ARGUMENT", "Missing displayUid argument");
         return true;
     }

     int display_uid = std::get<int>(display_uid_it->second);
     VirtualDisplay::Orientation orientation = VirtualDisplayControl::GetDisplayOrientation(display_uid);

     result->Success(flutter::EncodableValue(static_cast<int>(orientation)));
  } else if (method_call.method_name().compare("setMultiDisplayMode") == 0) {
     auto mode_it = args->find(flutter::EncodableValue("mode"));
     auto primary_id_it = args->find(flutter::EncodableValue("primaryDisplayId"));

     if (mode_it == args->end()) {
         result->Error("MISSING_ARGUMENT", "Missing mode argument");
         return true;
     }

     int mode = std::get<int>(mode_it->second);
     int primary_display_id = 0;
     if (primary_id_it != args->end()) {
         primary_display_id = std::get<int>(primary_id_it->second);
     }

     bool success = VirtualDisplayControl::SetMultiDisplayMode(
         static_cast<VirtualDisplayControl::MultiDisplayMode>(mode),
         primary_display_id);

     result->Success(flutter::EncodableValue(success));
  } else if (method_call.method_name().compare("getCurrentMultiDisplayMode") == 0) {
     VirtualDisplayControl::MultiDisplayMode mode = VirtualDisplayControl::GetCurrentMultiDisplayMode();
     result->Success(flutter::EncodableValue(static_cast<int>(mode)));
  } else if (method_call.method_name() == "verifyExclusiveTarget") {
     const auto it = args->find(flutter::EncodableValue("displayUid"));
     const auto uid = it == args->end() ? nullptr : std::get_if<int>(&it->second);
     result->Success(flutter::EncodableValue(uid && VirtualDisplayControl::VerifyExclusiveTarget(*uid)));
  } else if (method_call.method_name().compare("setPrimaryDisplayOnly") == 0) {
     auto display_uid_it = args->find(flutter::EncodableValue("displayUid"));

     if (display_uid_it == args->end()) {
         result->Error("MISSING_ARGUMENT", "Missing displayUid argument");
         return true;
     }

     int display_uid = std::get<int>(display_uid_it->second);
     bool success = VirtualDisplayControl::SetPrimaryDisplayOnly(display_uid);

     result->Success(flutter::EncodableValue(success));
  } else if (method_call.method_name() == "retainDisplayForHandoff") {
     try {
         const auto read = [&](const char* name) { return std::get<int>(args->at(flutter::EncodableValue(name))); };
         const auto viewer = std::get<std::string>(args->at(flutter::EncodableValue("viewer")));
         result->Success(flutter::EncodableValue(VirtualDisplayControl::RetainDisplayForHandoff(
             read("displayUid"), viewer, read("width"), read("height"), read("hz"))));
     } catch (const std::exception&) { result->Error("DISPLAY_HANDOFF_FAILED", "Cannot retain display resources"); }
  } else if (method_call.method_name() == "recoverDisplayHandoff") {
     try {
         int uid = -1, width = 0, height = 0, hz = 0; std::string viewer;
         if (!VirtualDisplayControl::RecoverDisplayHandoff(uid, viewer, width, height, hz)) {
             result->Success();
         } else {
             result->Success(flutter::EncodableValue(flutter::EncodableMap{
                 {flutter::EncodableValue("displayUid"), flutter::EncodableValue(uid)},
                 {flutter::EncodableValue("viewer"), flutter::EncodableValue(viewer)},
                 {flutter::EncodableValue("width"), flutter::EncodableValue(width)},
                 {flutter::EncodableValue("height"), flutter::EncodableValue(height)},
                 {flutter::EncodableValue("hz"), flutter::EncodableValue(hz)}}));
         }
     } catch (const std::exception&) { result->Error("DISPLAY_HANDOFF_FAILED", "Cannot recover display resources"); }
  } else if (method_call.method_name().compare("restoreDisplayConfiguration") == 0) {
     bool success = VirtualDisplayControl::RestoreDisplayConfiguration();
     result->Success(flutter::EncodableValue(success));
  } else if (method_call.method_name().compare("hasPendingConfiguration") == 0) {
     bool has_pending = VirtualDisplayControl::HasPendingConfiguration();
     result->Success(flutter::EncodableValue(has_pending));
  } else {
    return false;
  }
  return true;
}

}  // namespace hardware_simulator
