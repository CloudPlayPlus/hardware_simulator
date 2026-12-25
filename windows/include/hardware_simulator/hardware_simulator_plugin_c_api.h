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

// Desktop-wide input only. Neither acceptance result confirms delivery to an
// application. A queued packet must never be submitted a second time.
typedef enum HardwareSimulatorInputResult {
  HARDWARE_SIMULATOR_INPUT_FAILED = 0,
  HARDWARE_SIMULATOR_INPUT_QUEUED = 1,
  HARDWARE_SIMULATOR_INPUT_LOCAL = 2
} HardwareSimulatorInputResult;

FLUTTER_PLUGIN_EXPORT HardwareSimulatorInputResult
HardwareSimulatorDispatchInput(const INPUT* input);

#if defined(__cplusplus)
}  // extern "C"
#endif

#endif  // FLUTTER_PLUGIN_HARDWARE_SIMULATOR_PLUGIN_C_API_H_
