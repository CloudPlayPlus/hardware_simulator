#pragma once
#include <flutter/plugin_registrar_windows.h>
#include <atomic>
#include <map>
#include <optional>

namespace hardware_simulator {

// Dart callback IDs are local to an engine. Native observers share a process.
class SubscriptionIds {
 public:
  int Bind(int id) {
    auto [it, added] = ids_.try_emplace(id, 0);
    if (added) it->second = ++next_;
    return it->second;
  }
  template<class Remove>
  void RemoveOne(int id, Remove remove) {
    const auto it = ids_.find(id);
    if (it == ids_.end()) return;
    remove(it->second);
    ids_.erase(it);
  }
  template<class Remove>
  void Clear(Remove remove) {
    for (const auto& item : ids_) remove(item.second);
    ids_.clear();
  }
 private:
  inline static std::atomic<int> next_{0};
  std::map<int, int> ids_;
};

struct WindowBindings {
  flutter::PluginRegistrarWindows* registrar_ = nullptr;
  HWND flutter_view_window_ = nullptr;
  HWND main_window_ = nullptr;
  HWND windows_editing_window_ = nullptr;
  HWND rumble_window_ = nullptr;
  UINT rumble_message_id_ = 0;
  UINT windows_editing_message_id_ = 0;
  std::optional<int> rumble_proc_id_;
  std::optional<int> windows_editing_proc_id_;
  std::optional<int> dpi_monitor_proc_id_;
  std::optional<int> raw_input_proc_id_;
  SubscriptionIds cursor_image_ids_;
  SubscriptionIds cursor_position_ids_;
  SubscriptionIds display_callback_ids_;
};

}  // namespace hardware_simulator
