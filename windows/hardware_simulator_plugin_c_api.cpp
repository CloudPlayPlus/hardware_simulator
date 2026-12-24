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

int HardwareSimulatorSendInput(const INPUT* input) {
  if (!input) return 0;
  INPUT copy = *input;
  return hardware_simulator::send_input_verified(copy) ? 1 : 0;
}
