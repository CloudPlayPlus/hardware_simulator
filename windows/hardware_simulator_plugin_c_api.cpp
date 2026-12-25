#include "include/hardware_simulator/hardware_simulator_plugin_c_api.h"

#include <flutter/plugin_registrar_windows.h>

#include "hardware_simulator_plugin.h"
#include "input/input_dispatcher.h"

void HardwareSimulatorPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  hardware_simulator::HardwareSimulatorPlugin::RegisterWithRegistrar(
      flutter::PluginRegistrarManager::GetInstance()
          ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar),
      FlutterDesktopPluginRegistrarGetMessenger(registrar));
}

HardwareSimulatorInputResult HardwareSimulatorDispatchInput(const INPUT* input) {
  using hardware_simulator::DispatchResult;
  if (!input || (input->type != INPUT_MOUSE && input->type != INPUT_KEYBOARD))
    return HARDWARE_SIMULATOR_INPUT_FAILED;
  try {
    switch (hardware_simulator::DispatchDesktopInput(*input)) {
      case DispatchResult::queued: return HARDWARE_SIMULATOR_INPUT_QUEUED;
      case DispatchResult::local: return HARDWARE_SIMULATOR_INPUT_LOCAL;
      case DispatchResult::failed: return HARDWARE_SIMULATOR_INPUT_FAILED;
    }
  } catch (...) {
    // Never propagate a worker creation failure across the C ABI.
  }
  return HARDWARE_SIMULATOR_INPUT_FAILED;
}
