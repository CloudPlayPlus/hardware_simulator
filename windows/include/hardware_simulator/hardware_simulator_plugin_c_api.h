#ifndef FLUTTER_PLUGIN_HARDWARE_SIMULATOR_PLUGIN_C_API_H_
#define FLUTTER_PLUGIN_HARDWARE_SIMULATOR_PLUGIN_C_API_H_

#include <flutter_plugin_registrar.h>
#include <windows.h>

#ifdef FLUTTER_PLUGIN_IMPL
#define FLUTTER_PLUGIN_EXPORT __declspec(dllexport)
#else
#define FLUTTER_PLUGIN_EXPORT __declspec(dllimport)
#endif

#if defined(__cplusplus)
extern "C" {
#endif

FLUTTER_PLUGIN_EXPORT void HardwareSimulatorPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar);

// Native callers use the same desktop-service/direct-input route as the
// hardware_simulator plugin's Flutter APIs. The caller owns the INPUT value.
FLUTTER_PLUGIN_EXPORT int HardwareSimulatorSendInput(const INPUT* input);

#if defined(__cplusplus)
}  // extern "C"
#endif

#endif  // FLUTTER_PLUGIN_HARDWARE_SIMULATOR_PLUGIN_C_API_H_
