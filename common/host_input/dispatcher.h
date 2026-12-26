#pragma once

#include <array>
#include <bitset>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <functional>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <thread>

#include "gamepads.h"
#include "input_packet.h"

namespace hardware_simulator::host_input {

struct KeyboardPolicy {
  uint8_t (*normalize)(uint8_t) = nullptr;
  // 无原生切源时由有序占位交给平台处理器。
  std::function<void(const std::bitset<256>&, const std::array<unsigned, 256>&,
                     const std::function<void(const Packet&)>&)> select_source;
};

struct Config {
  int level = 0;  // 禁止、协作、直接控制
  int screen = 0;
  int raw = 0;
  bool login = false;
};

struct Counters {
  int64_t received = 0, rejected = 0, discarded = 0, submitted = 0;
  int64_t coalesced = 0, abs_received = 0, abs_processed = 0, depth = 0,
          in_flight = 0;
  int64_t wait50 = 0, wait95 = 0, wait_max = 0, total50 = 0, total95 = 0,
          total_max = 0, last_abs = 0;
  int64_t peak = 0, wait_us = 0, total_us = 0, tail_us = 0;
};

struct Snapshot {
  uint64_t moves = 0, interactions = 0, releases = 0;
  float x = 0, y = 0;
  bool left = false;
  Counters counts;
};

// 一个进程一个提交点。状态的领取和撤权在同一锁下排序，注入时不持锁。
class Dispatcher {
 public:
  using Sink = std::function<void(int, int, const Packet&)>;
  // 覆盖 #1393 的 2870 点逐点对照段，并限制异常发送者的内存占用。
  static constexpr size_t kLimit = 4096;
  explicit Dispatcher(Sink sink, Gamepads* pads = nullptr,
                      KeyboardPolicy keyboard = {});
  ~Dispatcher();
  int Open(bool coalesce = true, const std::string& pair = {},
           bool gamepad_only = false);
  bool Configure(int id, Config config);
  void Close(int id);
  int64_t Receive(int id, const uint8_t* bytes, size_t size, bool binary);
  // 票号 0 查询撤权清理，正票号查询有序占位。返回 1 就绪、0 等待、-1 失效。
  int Probe(int id, int64_t ticket, Snapshot* snapshot = nullptr,
            bool metrics = false);
  void Fallback(int id, int64_t ticket, PointerFallback pointer);
  void Complete(int id, int64_t ticket);

 private:
  using Clock = std::chrono::steady_clock;
  struct Item {
    int64_t seq;
    Clock::time_point received;
    Packet data;
    Config config;
    bool first_pad = false;
  };
  struct Latency {
    std::array<int64_t, 768> bins{};
    int64_t maximum = 0;
    void Record(int64_t us);
    int64_t Percentile(int64_t rank) const;
  };
  struct Session {
    int id = 0;
    std::string pair;
    int group = 0;
    bool gamepad_only = false;
    std::bitset<4> seen_pads;
    std::shared_ptr<std::atomic<bool>> pad_failure;
    Latency wait, total;
    bool coalesce = true;
    Config config;
    std::deque<Item> pending;
    bool closing = false, reset = false;
    int64_t barrier = 0;
    Clock::time_point deadline{};
    Snapshot snapshot;
    Counters counts;
    // 以下只由工作线程访问。
    std::bitset<256> keys;
    std::bitset<6> buttons;
    std::array<uint8_t, 2> fallback_buttons{};
    std::optional<AbsoluteMove> position;
  };
  void Fence(Session& session, bool closing);
  void Run();
  void Apply(int id, Session& session, Config config, const Packet& packet,
             Snapshot& snapshot);
  void Release(int id, Session& session);

  Sink sink_;
  Gamepads* pads_;
  KeyboardPolicy keyboard_;
  std::mutex mutex_;
  std::condition_variable wake_;
  std::map<int, Session> sessions_;
  int64_t next_ = 0;
  bool stopping_ = false;
  std::array<unsigned, 256> keys_{};
  std::array<unsigned, 6> buttons_{};
  std::thread worker_;
};

}  // namespace hardware_simulator::host_input
