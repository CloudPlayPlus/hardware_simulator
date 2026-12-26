#pragma once

#include <cstddef>
#include <cstdint>
#include <variant>

namespace hardware_simulator::host_input {

// 对已经绑定的 Host 二进制消息，只有 Unhandled 可继续由原处理器消费。
struct Unhandled {};
struct Malformed {};
struct NextInputSource {};
// 仅限本机触摸/笔占位的回执。正值按下，负值松开，零只移动。
struct PointerFallback {
  float x, y;
  int button;
  bool pen;
};

struct AbsoluteMove {
  std::uint8_t screen;
  float x, y;
};
struct RelativeMove {
  std::uint8_t screen;
  float dx, dy;
};
struct Scroll {
  float dx, dy;
  std::uint8_t source, kind, phase;
  bool momentum;
};
struct MouseButton {
  std::uint8_t id;
  bool down;
};
struct Key {
  std::uint8_t code;
  bool down;
};
struct Gamepad {
  std::uint8_t slot;
  std::uint16_t buttons;
  std::uint8_t lt, rt;
  std::int16_t lx, ly, rx, ry;
};

using Packet = std::variant<Unhandled, Malformed, AbsoluteMove, RelativeMove,
                            Scroll, MouseButton, Key, Gamepad, NextInputSource,
                            PointerFallback>;

// 只解析 rd.control 前缀，返回值不借用收包缓冲区。接管范围由本机绑定决定。
// 解析成功仍须校验会话、权限、映射和后端数值范围。
[[nodiscard]] Packet Decode(const std::uint8_t* data, std::size_t size,
                            bool gamepad_enabled) noexcept;

}  // namespace hardware_simulator::host_input
