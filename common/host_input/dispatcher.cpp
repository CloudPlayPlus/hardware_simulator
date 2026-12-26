#include "dispatcher.h"

#include <algorithm>
#include <atomic>
#include <climits>
#include <cmath>
#include <utility>

namespace hardware_simulator::host_input {

Dispatcher::Dispatcher(Sink sink, Gamepads* pads, KeyboardPolicy keyboard)
    : sink_(std::move(sink)), pads_(pads), keyboard_(std::move(keyboard)),
      worker_([this] { Run(); }) {}

Dispatcher::~Dispatcher() {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    stopping_ = true;
    for (auto& pair : sessions_) Fence(pair.second, true);
    wake_.notify_all();
  }
  worker_.join();
}

// 微秒直方图。每 32 桶步长翻倍，分位数取所在桶上界，最大值精确记录。
void Dispatcher::Latency::Record(int64_t us) {
  maximum = (std::max)(maximum, us);
  size_t start = 0;
  while (us >= 64 && start + 64 < bins.size()) {
    us >>= 1;
    start += 32;
  }
  ++bins[start + static_cast<size_t>((std::min<int64_t>)(63, us))];
}

int64_t Dispatcher::Latency::Percentile(int64_t rank) const {
  if (!rank) return 0;
  for (size_t i = 0; i < bins.size(); ++i) {
    rank -= bins[i];
    if (rank <= 0) {
      if (i < 64) return static_cast<int64_t>(i);
      if (i == bins.size() - 1) return maximum;
      const auto bound =
          (static_cast<int64_t>(33 + i % 32) << (i / 32 - 1)) - 1;
      return (std::min)(maximum, bound);
    }
  }
  return maximum;
}

int Dispatcher::Open(bool coalesce, const std::string& pair, bool gamepad_only) {
  if (gamepad_only && (!pads_ || pair.empty())) return 0;
  static std::atomic<int64_t> ids{0};
  const auto id = ++ids;
  if (id > INT_MAX) return 0;
  std::lock_guard<std::mutex> lock(mutex_);
  auto& session = sessions_.try_emplace(static_cast<int>(id)).first->second;
  session.id = static_cast<int>(id);
  session.coalesce = coalesce;
  session.gamepad_only = gamepad_only;
  session.group = session.id;
  if (!pair.empty()) {
    for (const auto& entry : sessions_) {
      if (!entry.second.closing && entry.second.pair == pair) {
        session.group = entry.second.group;
        break;
      }
    }
    session.pair = pair;
  }
  return static_cast<int>(id);
}

void Dispatcher::Fence(Session& s, bool closing) {
  if (pads_) {
    const bool shared = !s.pair.empty() && std::any_of(
        sessions_.begin(), sessions_.end(), [&](const auto& entry) {
          const auto& other = entry.second;
          return other.id != s.id && other.group == s.group && !other.closing &&
                 other.config.level && !other.config.login;
        });
    pads_->Reset(s.id, s.group, shared);
    s.seen_pads.reset();
  }
  s.reset = true;
  s.closing = closing;
  s.counts.discarded += static_cast<int64_t>(s.pending.size());
  s.pending.clear();
  s.barrier = 0;
  s.snapshot = {};
}

bool Dispatcher::Configure(int id, Config config) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = sessions_.find(id);
  if (it == sessions_.end() || it->second.closing || config.level < 0 ||
      config.level > 2)
    return false;
  auto& s = it->second;
  if (s.gamepad_only && (config.login || config.level != 2)) config.level = 0;
  if (config.level < s.config.level || config.screen != s.config.screen ||
      config.raw != s.config.raw || config.login != s.config.login) {
    Fence(s, false);
  }
  ++next_;  // 即使权限升级，也不能把两侧的点合成一次注入。
  s.config = config;
  wake_.notify_one();
  return true;
}

void Dispatcher::Close(int id) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = sessions_.find(id);
  if (it == sessions_.end()) return;
  ++next_;
  Fence(it->second, true);
  wake_.notify_one();
}

int64_t Dispatcher::Receive(int id, const uint8_t* bytes, size_t size,
                            bool binary) {
  const auto received = Clock::now();
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = sessions_.find(id);
  if (it == sessions_.end() || it->second.closing) return -1;
  auto& s = it->second;
  const auto seq = ++next_;
  ++s.counts.received;
  ++s.counts.rejected;
  // RemoteApp 的控制通道禁止产生桌面键鼠或 Dart 输入占位。
  if (s.gamepad_only) {
    if (!binary || !bytes || !size) return -1;
    if (bytes[0] == 0 || bytes[0] == 128) {
      --s.counts.received;
      --s.counts.rejected;
      return 0;
    }
    if (bytes[0] != 17 || size != 14) return -1;
  }
  Packet packet = Unhandled{};
  bool first_pad = false;
  if (binary) {
    packet = Decode(bytes, size, pads_ != nullptr);
    if (s.config.login && std::holds_alternative<Gamepad>(packet)) return -1;
    if (std::holds_alternative<Malformed>(packet)) return -1;
    if (std::holds_alternative<Unhandled>(packet)) {
      // 触摸、笔及未接管的手柄由原处理器提交。心跳不等待输入。
      if (!((bytes[0] >= 11 && bytes[0] <= 15) || bytes[0] == 17 ||
            bytes[0] == 23)) {
        --s.counts.received;
        --s.counts.rejected;
        return 0;
      }
      if (s.config.login) return -1;
    }
    if (!s.config.level) return -1;
    if (auto pad = std::get_if<Gamepad>(&packet)) {
      first_pad = !s.seen_pads.test(pad->slot);
      s.seen_pads.set(pad->slot);
      if (!s.pair.empty() && s.coalesce && !s.pending.empty()) {
        auto& tail = s.pending.back();
        auto previous = std::get_if<Gamepad>(&tail.data);
        if (!tail.first_pad && tail.seq == seq - 1 && previous &&
            CanMergeAxes(*previous, *pad)) {
          tail = {seq, received, packet, s.config};
          --s.counts.rejected;
          ++s.counts.coalesced;
          return -1;
        }
      }
    }
    if (bytes[0] == 23) {
      if (size != 1) return -1;
      if (keyboard_.select_source) packet = NextInputSource{};
    }
    if (auto m = std::get_if<AbsoluteMove>(&packet)) {
      if (m->screen != s.config.screen) return -1;
      ++s.counts.abs_received;
      // 全进程接收序号连续且仍在队尾，说明未跨会话、控制变更或按键边界。
      if (s.coalesce && !s.pending.empty() && s.pending.back().seq == seq - 1 &&
          std::holds_alternative<AbsoluteMove>(s.pending.back().data)) {
        s.pending.back() = {seq, received, packet, s.config};
        --s.counts.rejected;
        ++s.counts.coalesced;
        return -1;
      }
    }
    if (auto m = std::get_if<RelativeMove>(&packet)) {
      if (m->screen != s.config.screen || std::fabs(m->dx) >= 2147483648.0f ||
          std::fabs(m->dy) >= 2147483648.0f)
        return -1;
    }
  } else if (!s.config.level || s.config.login) {
    --s.counts.received;
    --s.counts.rejected;
    return 0;
  }
  if (s.pending.size() >= kLimit) {
    Fence(s, true);
    wake_.notify_one();
    return -1;
  }
  --s.counts.rejected;
  s.counts.peak =
      (std::max)(s.counts.peak, static_cast<int64_t>(s.pending.size()) + 1);
  s.pending.push_back({seq, received, packet, s.config, first_pad});
  wake_.notify_one();
  return std::holds_alternative<Unhandled>(packet) ? seq : -1;
}

int Dispatcher::Probe(int id, int64_t ticket, Snapshot* snapshot,
                      bool metrics) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = sessions_.find(id);
  if (!ticket && pads_ && pads_->Releasing(id)) return 0;
  if (it == sessions_.end()) return -1;
  if (it->second.pad_failure && *it->second.pad_failure) {
    Fence(it->second, true);
    wake_.notify_one();
    return -1;
  }
  const auto& s = it->second;
  if (snapshot) {
    *snapshot = s.snapshot;
    auto& c = snapshot->counts;
    c = s.counts;
    c.depth = static_cast<int64_t>(s.pending.size());
    if (metrics) {
      const auto rank50 = (c.abs_processed + 1) / 2;
      const auto rank95 = (c.abs_processed * 95 + 99) / 100;
      c.wait50 = s.wait.Percentile(rank50);
      c.wait95 = s.wait.Percentile(rank95);
      c.wait_max = s.wait.maximum;
      c.total50 = s.total.Percentile(rank50);
      c.total95 = s.total.Percentile(rank95);
      c.total_max = s.total.maximum;
    }
  }
  if (!ticket) return s.reset ? 0 : 1;
  if (s.barrier == ticket) return 1;
  if (s.pending.empty() || s.pending.front().seq > ticket ||
      s.pending.back().seq < ticket)
    return -1;
  return 0;
}

void Dispatcher::Fallback(int id, int64_t ticket, PointerFallback pointer) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = sessions_.find(id);
  if (it == sessions_.end() || ticket <= 0 || it->second.barrier != ticket)
    return;
  auto& s = it->second;
  // 回退替换原占位，不能排到后续键鼠之后，也不能越过撤权或切屏。
  if (s.config.login || !s.config.level || !std::isfinite(pointer.x) ||
      !std::isfinite(pointer.y) || pointer.button < -5 || pointer.button > 5 ||
      s.pending.size() >= kLimit) {
    Fence(s, true);
  } else {
    s.pending.push_front({ticket, Clock::now(), pointer, s.config});
    s.barrier = 0;
  }
  wake_.notify_one();
}

void Dispatcher::Complete(int id, int64_t ticket) {
  std::lock_guard<std::mutex> lock(mutex_);
  auto it = sessions_.find(id);
  if (it == sessions_.end() || ticket <= 0 || it->second.barrier != ticket)
    return;
  it->second.barrier = 0;
  wake_.notify_one();
}

void Dispatcher::Run() {
  std::unique_lock<std::mutex> lock(mutex_);
  for (;;) {
    if (stopping_ && sessions_.empty()) return;
    auto chosen = sessions_.end();
    auto deadline = Clock::time_point::max();
    for (auto it = sessions_.begin(); it != sessions_.end(); ++it) {
      auto& s = it->second;
      if (s.barrier && Clock::now() >= s.deadline) Fence(s, true);
      if (s.reset) {
        chosen = it;
        break;
      }
      if (s.barrier) {
        deadline = (std::min)(deadline, s.deadline);
        continue;
      }
      if (!s.pending.empty() &&
          (chosen == sessions_.end() ||
           s.pending.front().seq < chosen->second.pending.front().seq))
        chosen = it;
    }
    if (chosen == sessions_.end()) {
      if (deadline == Clock::time_point::max())
        wake_.wait(lock);
      else
        wake_.wait_until(lock, deadline);
      continue;
    }
    const int id = chosen->first;
    auto& s = chosen->second;
    if (s.reset) {
      lock.unlock();
      Release(id, s);
      lock.lock();
      if (s.closing)
        sessions_.erase(chosen);
      else
        s.reset = false;
      continue;
    }
    auto item = s.pending.front();
    s.pending.pop_front();
    if (auto pad = std::get_if<Gamepad>(&item.data)) {
      if (!s.pad_failure)
        s.pad_failure = std::make_shared<std::atomic<bool>>(false);
      pads_->Submit(id, s.group, *pad, s.pad_failure, item.seq,
                    s.coalesce && !s.pair.empty(), item.first_pad);
      ++s.counts.submitted;
      continue;
    }
    if (std::holds_alternative<Unhandled>(item.data)) {
      s.barrier = item.seq;
      s.deadline = Clock::now() + std::chrono::seconds(5);
      continue;
    }
    // 降权和换屏在锁内清空旧项。升级不把已排队的协作 hover 提升为直接控制。
    auto snapshot = s.snapshot;
    s.counts.in_flight = 1;
    const auto started = Clock::now();
    lock.unlock();
    Apply(id, s, item.config, item.data, snapshot);
    lock.lock();
    s.counts.in_flight = 0;
    ++s.counts.submitted;
    using namespace std::chrono;
    const auto wait =
        duration_cast<microseconds>(started - item.received).count();
    s.counts.tail_us =
        duration_cast<microseconds>(Clock::now() - item.received).count();
    s.counts.total_us = (std::max)(s.counts.total_us, s.counts.tail_us);
    s.counts.wait_us = (std::max<int64_t>)(s.counts.wait_us, wait);
    if (std::holds_alternative<AbsoluteMove>(item.data)) {
      ++s.counts.abs_processed;
      s.counts.last_abs = s.counts.tail_us;
      s.wait.Record(wait);
      s.total.Record(s.counts.tail_us);
    }
    if (!s.reset) s.snapshot = snapshot;
  }
}

void Dispatcher::Apply(int id, Session& s, Config config, const Packet& packet,
                       Snapshot& snapshot) {
  auto send = [&](const Packet& p) { sink_(id, config.raw, p); };
  if (std::holds_alternative<NextInputSource>(packet)) {
    keyboard_.select_source(s.keys, keys_, send);
  } else if (auto pointer = std::get_if<PointerFallback>(&packet)) {
    send(AbsoluteMove{static_cast<uint8_t>(config.screen),
                      std::clamp(pointer->x, 0.0f, 1.0f),
                      std::clamp(pointer->y, 0.0f, 1.0f)});
    auto& held = s.fallback_buttons[pointer->pen ? 1 : 0];
    const auto code = static_cast<uint8_t>(std::abs(pointer->button));
    if (pointer->button > 0 && !held) {
      held = code;
      if (++buttons_[code] == 1) send(MouseButton{code, true});
    } else if (pointer->button < 0 && held == code) {
      held = 0;
      if (--buttons_[code] == 0) {
        send(MouseButton{code, false});
        if (code == 1) ++snapshot.releases;
      }
    }
  } else if (auto key = std::get_if<Key>(&packet)) {
    const auto code = keyboard_.normalize ? keyboard_.normalize(key->code) : key->code;
    if (s.keys[code] == key->down) return;
    s.keys[code] = key->down;
    if (key->down ? ++keys_[code] == 1 : --keys_[code] == 0)
      send(Key{code, key->down});
  } else if (auto abs = std::get_if<AbsoluteMove>(&packet)) {
    s.position = *abs;
    ++snapshot.moves;
    snapshot.x = abs->x;
    snapshot.y = abs->y;
    if (config.level == 2 || s.buttons.any()) send(packet);
    if (s.buttons.any()) ++snapshot.interactions;
  } else if (auto button = std::get_if<MouseButton>(&packet)) {
    const auto code = button->id;
    if (s.buttons[code] == button->down) return;
    if (button->down && s.buttons.none() && config.level == 1 && s.position)
      send(*s.position);
    s.buttons[code] = button->down;
    snapshot.left = s.buttons[1];
    ++snapshot.interactions;
    if (button->down ? ++buttons_[code] == 1 : --buttons_[code] == 0) {
      send(packet);
      if (!button->down && code == 1) ++snapshot.releases;
    }
  } else {
    if (std::holds_alternative<Scroll>(packet) && config.level == 1 &&
        s.position)
      send(*s.position);
    // 协作模式只抑制空闲绝对定位，锁定鼠标的相对位移仍需实时发送。
    if (s.buttons.any()) ++snapshot.interactions;
    send(packet);
  }
}

void Dispatcher::Release(int id, Session& s) {
  for (bool modifiers : {false, true}) {
    for (int i = 0; i < 256; ++i) {
      if (!s.keys[i]) continue;
      const bool modifier = (i >= 0x10 && i <= 0x12) || i == 0x5b ||
                            i == 0x5c || (i >= 0xa0 && i <= 0xa5);
      if (modifier == modifiers && --keys_[i] == 0)
        sink_(id, 0, Key{static_cast<uint8_t>(i), false});
    }
  }
  for (uint8_t i = 1; i <= 5; ++i) {
    if (s.buttons[i] && --buttons_[i] == 0) sink_(id, 0, MouseButton{i, false});
  }
  for (auto& button : s.fallback_buttons) {
    if (button && --buttons_[button] == 0) sink_(id, 0, MouseButton{button, false});
    button = 0;
  }
  s.position.reset();
  s.keys.reset();
  s.buttons.reset();
}

}  // namespace hardware_simulator::host_input
