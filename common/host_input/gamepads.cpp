#include "gamepads.h"

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <deque>
#include <map>
#include <mutex>
#include <optional>
#include <utility>

namespace hardware_simulator::host_input {
using Clock = std::chrono::steady_clock;

struct Gamepads::State {
  using Key = std::pair<int, uint8_t>;
  struct Report {
    uint64_t serial;
    Gamepad value;
    int owner;
    int64_t seq;
    bool first;
  };
  struct Slot {
    int owner = 0;
    int retired_by = 0;
    int64_t last_seq = 0;
    Key key;
    std::shared_ptr<std::atomic<bool>> failed;
    bool live = true;
    int device = 0;
    std::deque<Report> reports;
    std::optional<Feedback> rumble;
    uint64_t serial = 0;
    Clock::time_point retry{};
  };
  std::mutex mutex;
  std::condition_variable wake;
  uint64_t serial = 0;
  std::map<Key, std::shared_ptr<Slot>> active;
  std::map<Key, Clock::time_point> cooldown;
  std::deque<std::shared_ptr<Slot>> retired;
  // 共享槽的归零和停振同样需要等后端确认，再完成撤权。
  std::deque<std::pair<int, std::shared_ptr<Slot>>> releases;
  // 工作线程每次只领取一个后端调用，移交时旧连接仍需等待在途调用。
  int in_flight = 0;
  bool wait_in_flight = false;
  bool stopping = false;

  void Retire(std::shared_ptr<Slot> slot, bool failed) {
    if (!slot->live) return;
    slot->live = false;
    slot->retired_by = slot->owner;
    slot->reports.clear();
    slot->rumble.reset();
    active.erase(slot->key);
    if (failed) cooldown[slot->key] = Clock::now() + std::chrono::seconds(1);
    retired.push_back(std::move(slot));
    wake.notify_one();
  }
};

Gamepads::Gamepads(Backend backend)
    : backend_(std::move(backend)),
      state_(std::make_shared<State>()),
      worker_([this] { Run(); }) {}
Gamepads::~Gamepads() {
  {
    std::lock_guard<std::mutex> guard(state_->mutex);
    state_->stopping = true;
    while (!state_->active.empty())
      state_->Retire(state_->active.begin()->second, false);
    state_->wake.notify_one();
  }
  worker_.join();
}

void Gamepads::Submit(int id, int group, const Gamepad& value,
                      const std::shared_ptr<std::atomic<bool>>& failed,
                      int64_t seq, bool coalesce, bool first) {
  std::lock_guard<std::mutex> guard(state_->mutex);
  const State::Key key{group, value.slot};
  auto retry = state_->cooldown.find(key);
  if (retry != state_->cooldown.end()) {
    if (Clock::now() < retry->second) return;
    state_->cooldown.erase(retry);
  }
  auto& slot = state_->active[key];
  if (!slot) {
    slot = std::make_shared<State::Slot>();
    slot->key = key;
    first = true;
  }
  // 另一路可能因文本占位而迟交旧输入。按 Host 收包序过滤，不能让
  // 旧的按下覆盖同组新通道已提交的松开，也不能夺回震动出口。
  if (seq <= slot->last_seq) return;
  slot->last_seq = seq;
  if (slot->owner != id) {
    slot->rumble.reset();
    slot->owner = id;
    slot->retry = {};
  }
  slot->failed = failed;
  // 设备创建或驱动阻塞时，调度器本身可能没有积压。这里仍检查原收包序号。
  if (coalesce && !slot->reports.empty()) {
    auto& last = slot->reports.back();
    if (!last.first && last.owner == id && last.seq + 1 == seq &&
        CanMergeAxes(last.value, value)) {
      last = {++state_->serial, value, id, seq, false};
      return;
    }
  }
  // 不单独丢弃数字边沿。过载只撤销这个槽，后续从新的完整快照恢复。
  if (slot->reports.size() >= 4096) {
    state_->Retire(slot, true);
    return;
  }
  slot->reports.push_back({++state_->serial, value, id, seq, first});
  state_->wake.notify_one();
}

void Gamepads::Reset(int id, int group, bool shared) {
  std::lock_guard<std::mutex> guard(state_->mutex);
  if (state_->in_flight == id) state_->wait_in_flight = true;
  for (uint8_t i = 0; i < 4; ++i) {
    const State::Key key{group, i};
    if (!shared) state_->cooldown.erase(key);
    auto it = state_->active.find(key);
    if (it == state_->active.end()) continue;
    auto slot = it->second;
    if (!shared) {
      state_->Retire(slot, false);
      slot->retired_by = id;
      continue;
    }
    auto& reports = slot->reports;
    reports.erase(std::remove_if(reports.begin(), reports.end(),
                                 [id](const auto& r) { return r.owner == id; }),
                  reports.end());
    if (slot->owner != id) continue;
    slot->owner = 0;
    slot->rumble.reset();
    reports.clear();
    state_->releases.emplace_back(id, slot);
    state_->wake.notify_one();
  }
}

bool Gamepads::Releasing(int id) {
  std::lock_guard<std::mutex> guard(state_->mutex);
  if (state_->wait_in_flight && state_->in_flight == id) return true;
  return std::any_of(state_->releases.begin(), state_->releases.end(),
                     [id](const auto& r) { return r.first == id; }) ||
         std::any_of(state_->retired.begin(), state_->retired.end(),
                     [id](const auto& s) { return s->retired_by == id; });
}

void Gamepads::Run() {
  auto& s = *state_;
  std::unique_lock<std::mutex> lock(s.mutex);
  for (;;) {
    s.in_flight = 0;
    s.wait_in_flight = false;
    if (!s.releases.empty()) {
      const auto [id, slot] = s.releases.front();
      lock.unlock();
      backend_.feedback(id, {22, slot->key.second, 0, 0, 0, 0});
      const bool ok = slot->device <= 0 || backend_.update(slot->device, Gamepad{});
      lock.lock();
      if (!ok && slot->live) {
        s.Retire(slot, true);
        slot->retired_by = id;
      }
      s.releases.pop_front();
      continue;
    }
    if (!s.retired.empty()) {
      auto slot = s.retired.front();
      const auto id = slot->owner;
      const auto index = slot->key.second;
      lock.unlock();
      if (slot->device > 0) {
        if (id) backend_.feedback(id, {22, index, 0, 0, 0, 0});
        // 即使归零失败也必须移除设备。移除失败则封闭会话。
        backend_.update(slot->device, Gamepad{});
        if (!backend_.remove(slot->device)) *slot->failed = true;
      }
      lock.lock();
      s.retired.pop_front();
      continue;
    }
    if (s.stopping) return;
    std::shared_ptr<State::Slot> slot;
    bool feedback = false;
    uint64_t next = UINT64_MAX;
    auto deadline = Clock::time_point::max();
    const auto now = Clock::now();
    for (auto& pair : s.active) {
      auto& pad = pair.second;
      if (!pad->reports.empty() && pad->reports.front().serial < next) {
        next = pad->reports.front().serial;
        slot = pad;
        feedback = false;
      }
      if (pad->rumble && pad->serial < next) {
        if (pad->retry > now) {
          deadline = (std::min)(deadline, pad->retry);
        } else {
          next = pad->serial;
          slot = pad;
          feedback = true;
        }
      }
    }
    if (!slot) {
      if (deadline == Clock::time_point::max())
        s.wake.wait(lock);
      else
        s.wake.wait_until(lock, deadline);
      continue;
    }
    if (*slot->failed) {
      s.Retire(slot, false);
      continue;
    }
    s.in_flight = slot->owner;
    if (!slot->device) {
      // 订阅只借用本次槽位实例。SDK 注销不保证等待已在途的回调。
      auto notify = [state = std::weak_ptr<State>(state_),
                     weak = std::weak_ptr<State::Slot>(slot)](uint8_t low,
                                                              uint8_t high) {
        auto queue = state.lock();
        auto pad = weak.lock();
        if (!queue || !pad) return;
        std::lock_guard<std::mutex> guard(queue->mutex);
        if (!pad->live || !pad->owner) return;
        pad->rumble = Feedback{22, pad->key.second, low, low, high, high};
        pad->serial = ++queue->serial;
        queue->wake.notify_one();
      };
      lock.unlock();
      const auto device = backend_.create(std::move(notify));
      lock.lock();
      slot->device = device;
      if (device <= 0) s.Retire(slot, true);
      // 在途创建可能已经被撤销。下一轮优先处理回收，不直接提交首包。
      continue;
    }
    if (feedback) {
      const auto id = slot->owner;
      const auto bytes = *slot->rumble;
      slot->rumble.reset();
      lock.unlock();
      const bool sent = backend_.feedback(id, bytes);
      lock.lock();
      if (!sent && slot->live && slot->owner == id) {
        if (!slot->rumble) slot->rumble = bytes;
        slot->retry = Clock::now() + std::chrono::milliseconds(16);
      }
    } else {
      s.in_flight = slot->reports.front().owner;
      const auto value = slot->reports.front().value;
      slot->reports.pop_front();
      lock.unlock();
      const bool ok = backend_.update(slot->device, value);
      lock.lock();
      if (!ok) s.Retire(slot, true);
    }
  }
}
}  // namespace hardware_simulator::host_input
