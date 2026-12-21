#pragma once
#include <flutter_linux/flutter_linux.h>

#include "include/hardware_simulator/hardware_simulator_plugin.h"

// This file exposes some plugin internals for unit testing. See
// https://github.com/flutter/flutter/issues/88724 for current limitations
// in the unit-testable API.

// Handles the getPlatformVersion method call.
FlMethodResponse* get_platform_version();

#include <string>

// MethodChannel 的 UTF-8 String 转换；不按 Unicode 字符数截断字节。
inline std::string linux_committed_text_value(FlValue* value) {
  return std::string(fl_value_get_string(value));
}
