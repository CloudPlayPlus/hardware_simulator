#include "input_packet.h"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

namespace hardware_simulator::host_input {
namespace {

// 与客户端 InputProtocol 的小端布局一致。滚轮和移动字段都可能未对齐。
std::uint16_t ReadU16(const std::uint8_t* p) {
  return static_cast<std::uint16_t>(p[0] | (p[1] << 8));
}

std::int16_t ReadI16(const std::uint8_t* p) {
  const int value = ReadU16(p);
  return static_cast<std::int16_t>(value >= 0x8000 ? value - 0x10000 : value);
}

float ReadFloat(const std::uint8_t* p) {
  static_assert(sizeof(float) == 4 && std::numeric_limits<float>::is_iec559);
  const std::uint32_t bits =
      ReadU16(p) | (static_cast<std::uint32_t>(ReadU16(p + 2)) << 16);
  float value;
  std::memcpy(&value, &bits, sizeof(value));
  return value;
}

std::uint8_t KnownOrZero(std::uint8_t value, std::uint8_t max_value) {
  return value <= max_value ? value : 0;
}

}  // namespace

Packet Decode(const std::uint8_t* data, std::size_t size,
              bool gamepad_enabled) noexcept {
  if (!data || size == 0) return Malformed{};

  switch (data[0]) {
    case 2:    // RD_MOUSE_MOVE_ABS
    case 4: {  // RD_MOUSE_MOVE_REL
      if (size < 10) return Malformed{};
      const float x = ReadFloat(data + 2);
      const float y = ReadFloat(data + 6);
      if (!std::isfinite(x) || !std::isfinite(y)) return Malformed{};
      if (data[0] == 4) return RelativeMove{data[1], x, y};
      return AbsoluteMove{data[1], std::clamp(x, 0.0f, 1.0f),
                          std::clamp(y, 0.0f, 1.0f)};
    }
    case 5: {  // RD_MOUSE_SCROLL
      if (size < 13) return Malformed{};
      const float dx = ReadFloat(data + 1);
      const float dy = ReadFloat(data + 5);
      if (!std::isfinite(dx) || !std::isfinite(dy)) return Malformed{};
      // 与 Dart 的来源、种类和阶段未知值回退一致。
      return Scroll{dx,
                    dy,
                    KnownOrZero(data[9], 6),
                    KnownOrZero(data[10], 2),
                    KnownOrZero(data[11], 6),
                    data[12] != 0};
    }
    case 8:  // RD_MOUSE_BUTTON
      if (size < 3 || data[1] < 1 || data[1] > 5 || data[2] > 1) {
        return Malformed{};
      }
      return MouseButton{data[1], data[2] == 1};
    case 16:  // RD_KEY_EVENT
      if (size < 3 || data[2] > 1) return Malformed{};
      return Key{data[1], data[2] == 1};
    case 17:  // RD_GAMEPAD_EVENT
      if (!gamepad_enabled) return Unhandled{};
      if (size < 14 || data[1] >= 4) return Malformed{};
      return Gamepad{data[1],
                     ReadU16(data + 2),
                     data[4],
                     data[5],
                     ReadI16(data + 6),
                     ReadI16(data + 8),
                     ReadI16(data + 10),
                     ReadI16(data + 12)};
    default:
      return Unhandled{};
  }
}

}  // namespace hardware_simulator::host_input
