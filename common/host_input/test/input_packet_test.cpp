// Release 构建也要执行断言。
#ifdef NDEBUG
#undef NDEBUG
#endif

#include "../input_packet.h"

#include <cassert>
#include <cstdint>
#include <vector>

namespace {
using namespace hardware_simulator::host_input;
using Bytes = std::vector<std::uint8_t>;

Packet Parse(const Bytes& bytes, bool gamepad = true) {
  return Decode(bytes.data(), bytes.size(), gamepad);
}

// 来源为客户端 1fd51fcb 的 InputProtocol.encode*。逐字节截断不能退回 Dart。
template <class T>
T CheckFrame(const Bytes& bytes) {
  for (std::size_t n = 1; n < bytes.size(); ++n) {
    assert(std::holds_alternative<Malformed>(Decode(bytes.data(), n, true)));
  }
  assert(std::holds_alternative<T>(Parse(bytes)));
  // 刻意错开地址，附加的字节不能改变首帧。
  Bytes padded{0};
  padded.insert(padded.end(), bytes.begin(), bytes.end());
  padded.insert(padded.end(), {8, 1, 1});
  return std::get<T>(Decode(padded.data() + 1, padded.size() - 1, true));
}

void CheckViewerPackets() {
  const auto abs =
      CheckFrame<AbsoluteMove>({2, 7, 0, 0, 128, 62, 0, 0, 64, 63});
  assert(abs.screen == 7 && abs.x == 0.25f && abs.y == 0.75f);
  const auto rel = CheckFrame<RelativeMove>({4, 6, 0, 0, 96, 192, 0, 0, 0, 62});
  assert(rel.screen == 6 && rel.dx == -3.5f && rel.dy == 0.125f);

  const auto scroll =
      CheckFrame<Scroll>({5, 0, 0, 160, 191, 0, 0, 32, 64, 2, 2, 5, 1});
  assert(scroll.dx == -1.25f && scroll.dy == 2.5f);
  assert(scroll.source == 2 && scroll.kind == 2 && scroll.phase == 5 &&
         scroll.momentum);

  const auto button = CheckFrame<MouseButton>({8, 5, 1});
  assert(button.id == 5 && button.down);
  const auto key = CheckFrame<Key>({16, 162, 0});
  assert(key.code == 162 && !key.down);

  const Bytes pad{17, 3, 1, 132, 255, 127, 0, 128, 255, 127, 254, 255, 52, 18};
  const auto gamepad = CheckFrame<Gamepad>(pad);
  assert(gamepad.slot == 3 && gamepad.buttons == 0x8401);
  assert(gamepad.lt == 255 && gamepad.rt == 127);
  assert(gamepad.lx == -32768 && gamepad.ly == 32767);
  assert(gamepad.rx == -2 && gamepad.ry == 0x1234);
  assert(std::holds_alternative<Unhandled>(Parse(pad, false)));
  auto bad = pad;
  bad[1] = 4;
  assert(std::holds_alternative<Malformed>(Parse(bad)));
}

void CheckBoundaries() {
  assert(std::holds_alternative<Malformed>(Decode(nullptr, 0, true)));
  assert(std::holds_alternative<Malformed>(Decode(nullptr, 10, true)));
  for (const auto type : {0, 11, 14, 23, 255}) {
    assert(std::holds_alternative<Unhandled>(
        Parse({static_cast<std::uint8_t>(type)})));
  }
  assert(std::holds_alternative<Unhandled>(Parse({17}, false)));
  assert(std::holds_alternative<Key>(Parse({16, 65, 1}, false)));
  for (const Bytes& bytes :
       {Bytes{8, 0, 1}, Bytes{8, 6, 0}, Bytes{8, 1, 2}, Bytes{16, 65, 255}}) {
    assert(std::holds_alternative<Malformed>(Parse(bytes)));
  }
  const auto edge =
      std::get<AbsoluteMove>(Parse({2, 0, 0, 0, 128, 191, 0, 0, 0, 64}));
  assert(edge.x == 0 && edge.y == 1);
  const auto unknown =
      std::get<Scroll>(Parse({5, 0, 0, 0, 0, 0, 0, 0, 0, 7, 3, 7, 2}));
  assert(!unknown.source && !unknown.kind && !unknown.phase &&
         unknown.momentum);

  // 绝对移动的 NaN、相对移动的正无穷、滚轮的负无穷。
  assert(std::holds_alternative<Malformed>(
      Parse({2, 1, 0, 0, 192, 127, 0, 0, 0, 0})));
  assert(std::holds_alternative<Malformed>(
      Parse({4, 1, 0, 0, 0, 0, 0, 0, 128, 127})));
  assert(std::holds_alternative<Malformed>(
      Parse({5, 0, 0, 128, 255, 0, 0, 0, 0, 0, 0, 0, 0})));
}
}  // namespace

int main() {
  CheckViewerPackets();
  CheckBoundaries();
}
