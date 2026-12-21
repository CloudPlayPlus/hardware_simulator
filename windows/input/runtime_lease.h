#pragma once
#include <condition_variable>
#include <memory>
#include <mutex>

namespace hardware_simulator {

// First acquisition starts one runtime. The final release completes teardown
// outside the lifecycle lock before another generation can be constructed.
template<class Runtime>
class RuntimeLease {
  struct Pool {
    std::mutex mutex;
    std::condition_variable ready;
    std::unique_ptr<Runtime> instance;
    size_t users = 0;
    bool closing = false;
  };
  inline static Pool pool_;
 public:
  RuntimeLease() {
    std::unique_lock<std::mutex> lock(pool_.mutex);
    pool_.ready.wait(lock, [] { return !pool_.closing; });
    if (!pool_.instance) pool_.instance = std::make_unique<Runtime>();
    ++pool_.users;
  }
  RuntimeLease(const RuntimeLease&) = delete;
  RuntimeLease& operator=(const RuntimeLease&) = delete;
  Runtime* operator->() const { return pool_.instance.get(); }

  ~RuntimeLease() {
    std::unique_lock<std::mutex> lock(pool_.mutex);
    if (--pool_.users) return;
    pool_.closing = true;
    auto retiring = std::move(pool_.instance);
    lock.unlock();
    retiring.reset();
    lock.lock();
    pool_.closing = false;
    lock.unlock();
    pool_.ready.notify_all();
  }
};

}  // namespace hardware_simulator
