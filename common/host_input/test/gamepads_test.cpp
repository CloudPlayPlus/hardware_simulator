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

int main() {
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
}
