#pragma once

#include "../../common/host_input/dispatcher.h"

namespace hardware_simulator {
inline host_input::KeyboardPolicy WindowsHostKeyboard() {
  using namespace host_input;
  return {
      [](uint8_t code) -> uint8_t {
        // 通用 Shift/Ctrl/Alt 与左侧变体注入同一扫描码。
        if (code >= 16 && code <= 18)
          return static_cast<uint8_t>(160 + 2 * (code - 16));
        return code;
      },
      [](const auto& owned, const auto& keys, const auto& send) {
        // Win+Space 只临时抬起当前会话独占的修饰键。
        if (keys[32]) return;
        auto modifiers = [&](bool down) {
          for (uint8_t code : std::array<uint8_t, 6>{160, 161, 162, 163, 164, 165})
            if (owned[code] && keys[code] == 1) send(Key{code, down});
        };
        const bool win = keys[91] || keys[92];
        modifiers(false);
        if (!win) send(Key{91, true});
        send(Key{32, true});
        send(Key{32, false});
        if (!win) send(Key{91, false});
        modifiers(true);
      }};
}
}  // namespace hardware_simulator
