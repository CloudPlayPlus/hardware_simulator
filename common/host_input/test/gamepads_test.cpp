#ifdef NDEBUG
#undef NDEBUG
#endif
#include "../gamepads.h"

#include <atomic>
#include <cassert>
#include <future>
#include <vector>

#include "../dispatcher.h"

using namespace hardware_simulator::host_input;
using namespace std::chrono_literals;

template <typename F>
void Wait(F check) {
  auto end = std::chrono::steady_clock::now() + 3s;
  while (!check()) {
    assert(std::chrono::steady_clock::now() < end);
    std::this_thread::yield();
  }
}

// 已交给驱动的旧通道更新需要完成后才能确认撤权；新通道继续用原设备。
void TestTransferDuringUpdate() {
  std::promise<void> entered, resume;
  auto gate = resume.get_future();
  std::atomic<int> devices{0}, last{0};
  Gamepads pads({[&](Gamepads::Rumble) { return ++devices; },
                 [&](int, const Gamepad& p) {
                   if (p.lx == 1) {
                     entered.set_value();
                     gate.wait();
                   }
                   last = p.lx;
                   return true;
                 },
                 [](int) { return true; },
                 [](int, const Gamepads::Feedback&) { return true; }});
  Dispatcher d([](int, int, const Packet&) {}, &pads);
  const int app = d.Open(true, "pair", true);
  const int desktop = d.Open(true, "pair");
  d.Configure(app, {2});
  d.Configure(desktop, {2});
  uint8_t report[14] = {17, 0, 0, 0, 0, 0, 1};
  d.Receive(app, report, sizeof(report), true);
  assert(entered.get_future().wait_for(3s) == std::future_status::ready);
  report[6] = 2;
  d.Receive(desktop, report, sizeof(report), true);
  Wait([&] {
    Snapshot snapshot;
    return d.Probe(desktop, 0, &snapshot) == 1 && snapshot.counts.submitted == 1;
  });
  d.Close(app);
  assert(pads.Releasing(app));
  resume.set_value();
  Wait([&] { return d.Probe(app, 0) < 0 && last == 2; });
  assert(devices == 1);
}

int main() {
  TestTransferDuringUpdate();
  std::mutex m;
  std::vector<Gamepads::Rumble> callbacks;
  std::vector<std::pair<int, Gamepad>> states;
  std::vector<std::pair<int, Gamepads::Feedback>> replies;
  std::vector<int> removed;
  std::promise<void> allow, pending, late, done;
  auto start = allow.get_future(), finish = done.get_future();
  std::atomic<int> created{0}, keys{0}, attempts{0};
  std::atomic<bool> open{false};
  auto create = [&](Gamepads::Rumble r) {
    const auto i = ++created;
    {
      std::lock_guard<std::mutex> guard(m);
      callbacks.push_back(r);
    }
    if (i == 1) {
      pending.set_value();
      start.wait();
    }
    if (i == 6) {
      late.set_value();
      finish.wait();
    }
    return i == 7 ? -1 : i;
  };
  Gamepads pads({create,
                 [&](int i, const Gamepad& p) {
                   std::lock_guard<std::mutex> guard(m);
                   states.emplace_back(i, p);
                   return true;
                 },
                 [&](int i) {
                   std::lock_guard<std::mutex> guard(m);
                   removed.push_back(i);
                   return true;
                 },
                 [&](int id, const Gamepads::Feedback& f) {
                   const bool ready = open.load();
                   ++attempts;
                   if (!ready) return false;
                   std::lock_guard<std::mutex> guard(m);
                   replies.emplace_back(id, f);
                   return true;
                 }});
  Dispatcher d(
      [&](int, int, const Packet& p) {
        assert(std::holds_alternative<Key>(p));
        ++keys;
      },
      &pads);
  const int a = d.Open(), b = d.Open();
  auto send = [&](int id, uint8_t slot, uint8_t buttons, uint8_t trigger = 0) {
    const uint8_t bytes[14] = {17, slot, buttons, 0, trigger};
    assert(d.Receive(id, bytes, sizeof(bytes), true) < 0);
  };
  send(a, 0, 1);
  d.Configure(a, {2, 0, 0, true});
  send(a, 0, 1);
  d.Configure(a, {2});
  d.Configure(b, {2});
  send(a, 4, 1);
  send(a, 0, 1);
  assert(pending.get_future().wait_for(3s) == std::future_status::ready);
  send(a, 0, 0, 127);
  send(a, 0, 0);
  const uint8_t key[] = {16, 65, 1};
  d.Receive(a, key, 3, true);
  Wait([&] { return keys == 1; });
  allow.set_value();
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return states.size() == 3;
  });
  assert(states[0].second.buttons == 1 && !states[1].second.buttons &&
         states[1].second.lt == 127 && states[2].second.lt == 0);
  const auto old = callbacks.front();
  old(4, 5);
  Wait([&] { return attempts > 0; });
  old(6, 7);
  open = true;
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return !replies.empty();
  });
  assert(replies[0].first == a &&
         (replies[0].second == Gamepads::Feedback{22, 0, 6, 6, 7, 7}));
  for (uint8_t slot = 1; slot <= 3; ++slot) send(a, slot, slot);
  send(b, 0, 9);
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return states.size() == 7;
  });
  assert(states.back().first == 5 && states.back().second.buttons == 9);
  d.Configure(a, {0});
  Wait([&] { return d.Probe(a, 0) == 1; });
  assert(keys == 2 && removed.size() == 4 && states.size() == 11);
  assert(replies.size() == 5 && replies.back().second[2] == 0);
  old(10, 11);
  callbacks[4](12, 13);
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return replies.size() >= 6;
  });
  assert(replies[5].first == b && replies[5].second[2] == 12);
  d.Configure(a, {2});
  send(a, 0, 42);
  assert(late.get_future().wait_for(3s) == std::future_status::ready);
  d.Configure(a, {0});
  assert(d.Probe(a, 0) == 0);
  done.set_value();
  Wait([&] { return d.Probe(a, 0) == 1; });
  assert(removed.back() == 6 && states.back().first == 6 &&
         !states.back().second.buttons);
  d.Configure(a, {2});
  send(a, 0, 13);
  send(a, 1, 21);
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return states.back().first == 8;
  });
  assert(states.back().second.buttons == 21);
  d.Close(a);
  d.Close(b);
  Wait([&] { return d.Probe(a, 0) < 0 && d.Probe(b, 0) < 0; });
  assert(removed.size() == 7);
  old(55, 66);

  // 两个应用和直接控制同组，远程应用不接受桌面输入。
  const int app = d.Open(true, "pair", true);
  const int second = d.Open(true, "pair", true);
  const int desktop = d.Open(true, "pair");
  const int other = d.Open(true, "other", true);
  d.Configure(app, {1});
  send(app, 0, 1);
  d.Configure(app, {2});
  d.Configure(second, {2});
  d.Configure(desktop, {2});
  d.Configure(other, {2});
  const uint8_t ping[] = {0, 0};
  assert(d.Receive(app, ping, 2, true) == 0);
  assert(d.Receive(app, key, 3, true) < 0);
  assert(d.Receive(app, key, 3, false) < 0);
  const auto offset = states.size();
  send(app, 0, 2);
  send(second, 0, 3);
  send(desktop, 0, 4);
  send(other, 0, 5);
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return states.size() >= offset + 4;
  });
  assert(keys == 2 && created == 10);
  assert(states[offset].second.buttons == 2 &&
         states[offset + 1].first == 9 && states[offset + 2].first == 9 &&
         states[offset + 3].first == 10);
  d.Close(second);
  Wait([&] { return d.Probe(second, 0) < 0; });
  assert(removed.size() == 7 && states.size() == offset + 4);
  callbacks[8](20, 30);
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return replies.back().first == desktop && replies.back().second[2] == 20;
  });
  d.Configure(desktop, {0});
  Wait([&] { return d.Probe(desktop, 0) == 1; });
  assert(removed.size() == 7 && states.back().second.buttons == 0);
  send(app, 0, 6);
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return states.back().second.buttons == 6;
  });
  assert(states.back().first == 9);
  callbacks[8](21, 22);
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return replies.back().first == app && replies.back().second[2] == 21;
  });
  d.Close(app);
  d.Close(other);
  d.Close(desktop);
  Wait([&] { return d.Probe(app, 0) < 0 && d.Probe(other, 0) < 0; });
  assert(removed.size() == 9);

  // 桌面有未完成的文本占位时，旧快照不能在应用接手后才生效。
  const int blocked = d.Open(true, "delayed");
  const int active = d.Open(true, "delayed", true);
  d.Configure(blocked, {2});
  d.Configure(active, {2});
  const auto ticket = d.Receive(blocked, key, 3, false);
  Wait([&] { return d.Probe(blocked, ticket) == 1; });
  send(blocked, 0, 1);
  send(active, 0, 2);
  Wait([&] {
    std::lock_guard<std::mutex> guard(m);
    return states.back().second.buttons == 2;
  });
  d.Complete(blocked, ticket);
  d.Receive(blocked, key, 3, true);
  Wait([&] { return keys == 3; });
  d.Close(blocked);
  Wait([&] { return d.Probe(blocked, 0) < 0; });
  {
    std::lock_guard<std::mutex> guard(m);
    assert(states.back().second.buttons == 2);
  }
  d.Close(active);
  Wait([&] { return d.Probe(active, 0) < 0; });

  // 用文本占位稳定制造积压。摇杆末点、回中、按键、扳机和跨事件边界均保留。
  for (bool merge : {false, true}) {
    const int id = d.Open(merge, "coalesce");
    d.Configure(id, {2});
    const auto barrier = d.Receive(id, key, 3, false);
    Wait([&] { return d.Probe(id, barrier) == 1; });
    const auto base = states.size();
    auto axis = [&](uint8_t x, uint8_t button = 0, uint8_t lt = 0) {
      const uint8_t bytes[14] = {17, 0, button, 0, lt, 0, x};
      d.Receive(id, bytes, 14, true);
    };
    axis(1);
    axis(2);
    axis(3);
    axis(0);
    axis(4);
    axis(5, 1);
    axis(6, 0, 12);
    d.Receive(id, ping, 2, true);
    axis(7, 0, 12);
    axis(0);
    d.Complete(id, barrier);
    Wait([&] {
      std::lock_guard<std::mutex> guard(m);
      return states.size() > base && states.back().second.lx == 0 &&
             states.size() >= base + (merge ? 8 : 9);
    });
    std::vector<int> xs;
    for (size_t i = base; i < states.size(); ++i)
      xs.push_back(states[i].second.lx);
    assert(xs == (merge ? std::vector<int>{1, 3, 0, 4, 5, 6, 7, 0}
                        : std::vector<int>{1, 2, 3, 0, 4, 5, 6, 7, 0}));
    d.Close(id);
    Wait([&] { return d.Probe(id, 0) < 0; });
  }
}
