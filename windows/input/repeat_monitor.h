#pragma once
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <mutex>
#include <thread>
#include <unordered_map>

namespace hardware_simulator {

struct KeyState {
    bool isDown = false;
    std::chrono::steady_clock::time_point lastEventTime;
};

struct TouchState {
    bool isDown = false;
    double x = 0;
    double y = 0;
    int screenId = 0;
    std::chrono::steady_clock::time_point lastEventTime;
};


struct RepeatState {
  using Clock = std::chrono::steady_clock;
  bool enabled = true;
  std::unordered_map<uint16_t, KeyState> keys;
  std::unordered_map<uint32_t, TouchState> touches;
  uint16_t last_key = 0;

  template<class Key, class Touch>
  void Tick(Clock::time_point now, Key key, Touch touch) {
    if (!enabled) return;
    const auto it = keys.find(last_key);
    if (it != keys.end() && now - it->second.lastEventTime >= std::chrono::milliseconds(500))
      key(last_key);
    for (auto& [id, state] : touches) {
      if (now - state.lastEventTime >= std::chrono::milliseconds(300)) {
        touch(id, state);
        state.lastEventTime = now;
      }
    }
  }

  // Release callbacks erase from the live maps. The caller holds the event
  // lock throughout so an older up cannot overtake a new down.
  template<class Key, class Touch>
  void Release(Key key, Touch touch) {
    const auto held_keys = keys;
    const auto held_touches = touches;
    for (const auto& entry : held_keys) key(entry.first);
    for (const auto& [id, state] : held_touches) touch(id, state);
    keys.clear();
    touches.clear();
    last_key = 0;
  }
};

class RepeatMonitor {
 public:
  template<class Tick>
  explicit RepeatMonitor(Tick tick) : thread_([this, tick] {
    std::unique_lock<std::mutex> lock(mutex_);
    while (!stopping_) {
      lock.unlock();
      tick();
      lock.lock();
      wake_.wait_for(lock, std::chrono::milliseconds(50), [this] { return stopping_; });
    }
  }) {}

  ~RepeatMonitor() {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      stopping_ = true;
    }
    wake_.notify_one();
    thread_.join();
  }

 private:
  std::mutex mutex_;
  std::condition_variable wake_;
  bool stopping_ = false;
  std::thread thread_;
};

}  // namespace hardware_simulator
