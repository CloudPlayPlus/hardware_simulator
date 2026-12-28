#include "desktop_service_input_client.h"

#include <cstring>
#include <chrono>

#include "../cpp_log_shim.h"
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
#include "input_dispatcher.h"
#endif

namespace hardware_simulator {
namespace {

constexpr uint32_t kMsgKeyInput = 0x02;
constexpr uint32_t kMsgMouseInput = 0x03;
constexpr uint32_t kMsgGetCustomDisplayConfigs = 0x04;
constexpr uint32_t kMsgSetCustomDisplayConfigs = 0x05;
constexpr uint32_t kMsgTouchInput = 0x06;
constexpr uint32_t kMsgPenInput = 0x07;
constexpr uint32_t kMsgCustomDisplayConfigsResp = 0x84;
constexpr uint32_t kMsgBoolResp = 0x85;
constexpr uint32_t kMsgErrorResp = 0xFF;
constexpr uint32_t kMaxMessageSize = 4096;
constexpr uint32_t kMaxCustomDisplayConfigs = 5;
constexpr uint32_t kMaxTouchContacts = 10;
constexpr DWORD kConnectBusyWaitMs = 2;
constexpr DWORD kWriteTimeoutMs = 20;
constexpr uint32_t kMsgRestoreDisplayConfig = 0x09;
constexpr uint32_t kMsgRestoreDisplayConfigResp = 0x89;
constexpr uint32_t kMsgRestoreTemporaryDisplayConfig = 0x0a;
constexpr uint32_t kMsgRestoreTemporaryDisplayConfigResp = 0x8a;

#pragma pack(push, 1)
struct MsgHeader {
  uint32_t type;
  uint32_t payload_size;
  uint32_t seq;
};

struct KeyboardInputPayload {
  uint16_t vk;
  uint16_t scan_code;
  uint32_t flags;
};

struct MouseInputPayload {
  int32_t dx;
  int32_t dy;
  uint32_t flags;
  int32_t data;
};

struct TouchContactPayload {
  uint32_t pointer_id;
  uint32_t pointer_flags;
  int32_t x;
  int32_t y;
  uint32_t touch_flags;
  uint32_t touch_mask;
  int32_t contact_left;
  int32_t contact_top;
  int32_t contact_right;
  int32_t contact_bottom;
  uint32_t orientation;
  uint32_t pressure;
};

struct TouchInputPayload {
  uint32_t count;
  TouchContactPayload contacts[kMaxTouchContacts];
};

struct PenInputPayload {
  uint32_t pointer_id;
  uint32_t pointer_flags;
  int32_t x;
  int32_t y;
  uint32_t pen_flags;
  uint32_t pen_mask;
  uint32_t pressure;
  int32_t rotation;
  int32_t tilt_x;
  int32_t tilt_y;
};

struct CustomDisplayConfigPayload {
  uint32_t width;
  uint32_t height;
  uint32_t refresh_rate;
};

struct CustomDisplayConfigListPayload {
  uint32_t count;
  CustomDisplayConfigPayload configs[kMaxCustomDisplayConfigs];
};

struct BoolResponsePayload {
  uint32_t ok;
};
#pragma pack(pop)

static_assert(sizeof(MsgHeader) == 12, "MsgHeader size must match service IPC");
static_assert(sizeof(KeyboardInputPayload) == 8,
              "KeyboardInput size must match service IPC");
static_assert(sizeof(MouseInputPayload) == 16,
              "MouseInput size must match service IPC");
static_assert(sizeof(TouchContactPayload) == 48,
              "TouchContact size must match service IPC");
static_assert(sizeof(TouchInputPayload) == 484,
              "TouchInput size must match service IPC");
static_assert(sizeof(PenInputPayload) == 40,
              "PenInput size must match service IPC");
static_assert(sizeof(CustomDisplayConfigPayload) == 12,
              "CustomDisplayConfig size must match service IPC");
static_assert(sizeof(CustomDisplayConfigListPayload) == 64,
              "CustomDisplayConfigList size must match service IPC");
static_assert(sizeof(BoolResponsePayload) == 4,
              "BoolResponse size must match service IPC");

bool IsValidConfig(const VirtualDisplay::DisplayConfig& config) {
  return config.width > 0 && config.height > 0 && config.refresh_rate > 0;
}

// 取消只是请求；完成前不能释放 OVERLAPPED 或发送缓冲区。
bool CompleteIo(HANDLE pipe, OVERLAPPED& ov, DWORD timeout,
                HANDLE interrupt, DWORD& transferred) {
  HANDLE events[] = {ov.hEvent, interrupt};
  const DWORD wait = WaitForMultipleObjects(interrupt ? 2 : 1, events,
                                           FALSE, timeout);
  if (wait == WAIT_OBJECT_0) {
    return GetOverlappedResult(pipe, &ov, &transferred, FALSE) != FALSE;
  }
  CancelIoEx(pipe, &ov);
  GetOverlappedResult(pipe, &ov, &transferred, TRUE);
  return false;
}

bool WriteMessage(HANDLE pipe, HANDLE event, HANDLE interrupt,
                  const void* data, uint32_t size) {
  OVERLAPPED ov{};
  ov.hEvent = event;
  ResetEvent(event);
  DWORD written = 0;
  if (!WriteFile(pipe, data, size, &written, &ov)) {
    if (GetLastError() != ERROR_IO_PENDING ||
        !CompleteIo(pipe, ov, kWriteTimeoutMs, interrupt, written)) return false;
  }
  return written == size;
}

}  // namespace

DesktopServiceInputClient::DesktopServiceInputClient() {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return;
  DWORD size = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  std::vector<uint8_t> bytes(size);
  if (size && GetTokenInformation(token, TokenUser, bytes.data(), size, &size) &&
      IsWellKnownSid(reinterpret_cast<TOKEN_USER*>(bytes.data())->User.Sid, WinLocalSystemSid)) {
    direct_input_ = std::make_unique<desktop_svc::InputDispatcher>();
    CPPLOG_INFO("direct_input", "SYSTEM uses the in-process input dispatcher");
  }
  CloseHandle(token);
#endif
}

DesktopServiceInputClient& DesktopServiceInputClient::Instance() {
  static DesktopServiceInputClient client;
  return client;
}

DesktopServiceInputClient::~DesktopServiceInputClient() {
  Close();
}

void DesktopServiceInputClient::SetServiceAvailable(bool available) {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (direct_input_) return;
#endif
  std::unique_lock<std::mutex> lock(mutex_);
  service_available_ = available;
  if (!service_available_) {
    reset_requested_ = true;
    input_connected_ = false;
    input_queue_.clear();
    if (interrupt_event_) SetEvent(interrupt_event_);
  } else {
    StartInputThreadLocked();
  }
  input_cv_.notify_all();
  lock.unlock();
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (!available) CloseWindowPipe();
#endif
}

#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
void DesktopServiceInputClient::CloseWindowPipe() {
  std::lock_guard<std::mutex> lock(window_mutex_);
  if (window_pipe_ != INVALID_HANDLE_VALUE) CloseHandle(window_pipe_);
  window_pipe_ = INVALID_HANDLE_VALUE;
}

bool DesktopServiceInputClient::ProbeSecureWindow(DWORD& prompt, DWORD& display) {
  std::unique_lock<std::mutex> guard(control_mutex_, std::try_to_lock);
  if (!guard || !EnsureConnectedLocked()) return false;
  ControlConnection connection{this};
  desktop_ipc::SecureDisplay state{};
  if (!ExchangeRawLocked(desktop_ipc::MSG_SECURE_STATE, nullptr, 0,
      desktop_ipc::MSG_SECURE_STATE_RESP, &state, sizeof(state), 50)) return false;
  prompt = state.prompt;
  display = state.display;
  return true;
}

// 只有尚未选择服务时才允许本地投递。已提交的请求即使丢失回执也不能重放。
std::optional<bool> DesktopServiceInputClient::SendWindowRequest(
    const desktop_ipc::WindowInput& input, bool secure) {
  return SendWindowBatch(&input, 1, secure);
}

std::optional<bool> DesktopServiceInputClient::SendWindowBatch(
    const desktop_ipc::WindowInput* inputs, size_t count, bool secure) {
  if (!inputs || !count || count > desktop_ipc::kMaxWindowMoves || (secure && count != 1))
    return false;
  std::lock_guard<std::mutex> lock(window_mutex_);
  {
    std::lock_guard<std::mutex> state(mutex_);
    if (stop_requested_) return false;
    if (!service_available_) return std::nullopt;
  }
  if (window_pipe_ == INVALID_HANDLE_VALUE) window_pipe_ = TryConnect();
  if (window_pipe_ == INVALID_HANDLE_VALUE) return false;
  if (++window_seq_ == 0) ++window_seq_;
  struct Request {
    desktop_ipc::MsgHeader header;
    desktop_ipc::WindowInput body[desktop_ipc::kMaxWindowMoves];
  } request;
  const auto bytes = static_cast<uint32_t>(count * sizeof(*inputs));
  request.header = {secure ? desktop_ipc::MSG_SECURE_INPUT : desktop_ipc::MSG_WINDOW_INPUT,
                    bytes, window_seq_};
  memcpy(request.body, inputs, bytes);
  const auto request_size = static_cast<DWORD>(sizeof(request.header) + bytes);
  struct Response {
    desktop_ipc::MsgHeader header;
    desktop_ipc::BoolResponse body;
  } response{};
  OVERLAPPED ov{};
  ov.hEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!ov.hEvent) return false;
  DWORD size = 0;
  const bool done = TransactNamedPipe(window_pipe_, &request, request_size,
      &response, sizeof(response), &size, &ov) ||
      (GetLastError() == ERROR_IO_PENDING && CompleteIo(window_pipe_, ov, 40, nullptr, size));
  CloseHandle(ov.hEvent);
  if (!done || size != sizeof(response) || response.header.seq != window_seq_ ||
      response.header.type != desktop_ipc::MSG_BOOL_RESP ||
      response.header.payload_size != sizeof(response.body)) {
    CloseHandle(window_pipe_);
    window_pipe_ = INVALID_HANDLE_VALUE;
    return false;
  }
  return response.body.ok == 1;
}
#endif

bool DesktopServiceInputClient::SendInputMessage(const INPUT& input) {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (direct_input_) {
    if (!direct_input_->start()) return false;
    if (input.type == INPUT_KEYBOARD) {
      direct_input_->enqueue_keyboard({input.ki.wVk, input.ki.wScan, input.ki.dwFlags}, 1);
      return true;
    }
    if (input.type == INPUT_MOUSE) {
      direct_input_->enqueue_mouse({input.mi.dx, input.mi.dy, input.mi.dwFlags,
        static_cast<int32_t>(input.mi.mouseData)}, 1);
      return true;
    }
    return false;
  }
#endif
  std::lock_guard<std::mutex> lock(mutex_);
  if (!input_connected_) {
    return false;
  }

  switch (input.type) {
    case INPUT_KEYBOARD:
      return SendKeyboardLocked(input.ki);
    case INPUT_MOUSE:
      return SendMouseLocked(input.mi);
    default:
      return false;
  }
}

bool DesktopServiceInputClient::SendTouchInput(
    const POINTER_TYPE_INFO* pointers,
    uint32_t count) {
  if (!pointers || count == 0 || count > kMaxTouchContacts) {
    return false;
  }

  std::lock_guard<std::mutex> lock(mutex_);
  if (!input_connected_
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
      && !direct_input_
#endif
      ) {
    return false;
  }

  TouchInputPayload payload = {};
  payload.count = count;
  for (uint32_t i = 0; i < count; ++i) {
    if (pointers[i].type != PT_TOUCH) {
      return false;
    }
    const auto& source = pointers[i].touchInfo;
    auto& target = payload.contacts[i];
    target.pointer_id = source.pointerInfo.pointerId;
    target.pointer_flags = source.pointerInfo.pointerFlags;
    target.x = source.pointerInfo.ptPixelLocation.x;
    target.y = source.pointerInfo.ptPixelLocation.y;
    target.touch_flags = source.touchFlags;
    target.touch_mask = source.touchMask;
    target.contact_left = source.rcContact.left;
    target.contact_top = source.rcContact.top;
    target.contact_right = source.rcContact.right;
    target.contact_bottom = source.rcContact.bottom;
    target.orientation = source.orientation;
    target.pressure = source.pressure;
  }

#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (direct_input_) {
    static_assert(sizeof(payload) == sizeof(desktop_ipc::TouchInput));
    desktop_ipc::TouchInput direct{};
    memcpy(&direct, &payload, sizeof(direct));
    if (!direct_input_->start()) return false;
    direct_input_->enqueue_touch(direct, 1);
    return true;
  }
#endif
  uint8_t buffer[sizeof(MsgHeader) + sizeof(TouchInputPayload)] = {};
  MsgHeader header = {};
  header.type = kMsgTouchInput;
  header.payload_size = sizeof(TouchInputPayload);
  memcpy(buffer, &header, sizeof(header));
  memcpy(buffer + sizeof(header), &payload, sizeof(payload));
  return EnqueueLocked(buffer, sizeof(buffer));
}

bool DesktopServiceInputClient::SendPenInput(
    const POINTER_TYPE_INFO& pointer) {
  if (pointer.type != PT_PEN) {
    return false;
  }

  std::lock_guard<std::mutex> lock(mutex_);
  if (!input_connected_
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
      && !direct_input_
#endif
      ) {
    return false;
  }

  const auto& source = pointer.penInfo;
  PenInputPayload payload = {};
  payload.pointer_id = source.pointerInfo.pointerId;
  payload.pointer_flags = source.pointerInfo.pointerFlags;
  payload.x = source.pointerInfo.ptPixelLocation.x;
  payload.y = source.pointerInfo.ptPixelLocation.y;
  payload.pen_flags = source.penFlags;
  payload.pen_mask = source.penMask;
  payload.pressure = source.pressure;
  payload.rotation = source.rotation;
  payload.tilt_x = source.tiltX;
  payload.tilt_y = source.tiltY;

#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (direct_input_) {
    static_assert(sizeof(payload) == sizeof(desktop_ipc::PenInput));
    desktop_ipc::PenInput direct{};
    memcpy(&direct, &payload, sizeof(direct));
    if (!direct_input_->start()) return false;
    direct_input_->enqueue_pen(direct, 1);
    return true;
  }
#endif
  uint8_t buffer[sizeof(MsgHeader) + sizeof(PenInputPayload)] = {};
  MsgHeader header = {};
  header.type = kMsgPenInput;
  header.payload_size = sizeof(PenInputPayload);
  memcpy(buffer, &header, sizeof(header));
  memcpy(buffer + sizeof(header), &payload, sizeof(payload));
  return EnqueueLocked(buffer, sizeof(buffer));
}

bool DesktopServiceInputClient::GetCustomDisplayConfigs(
    std::vector<VirtualDisplay::DisplayConfig>& configs) {
  std::lock_guard<std::mutex> lock(control_mutex_);
  ControlConnection connection{this};
  if (!EnsureConnectedLocked()) {
    return false;
  }

  CustomDisplayConfigListPayload response = {};
  if (!ExchangeRawLocked(kMsgGetCustomDisplayConfigs, nullptr, 0,
                         kMsgCustomDisplayConfigsResp, &response,
                         sizeof(response)) ||
      response.count > kMaxCustomDisplayConfigs) {
    return false;
  }

  configs.clear();
  for (uint32_t i = 0; i < response.count; ++i) {
    const auto& item = response.configs[i];
    if (item.width == 0 || item.height == 0 || item.refresh_rate == 0) {
      return false;
    }
    configs.emplace_back(static_cast<int>(item.width),
                         static_cast<int>(item.height),
                         static_cast<int>(item.refresh_rate));
  }
  return true;
}

bool DesktopServiceInputClient::SetCustomDisplayConfigs(
    const std::vector<VirtualDisplay::DisplayConfig>& configs,
    bool& success) {
  success = false;
  if (configs.size() > kMaxCustomDisplayConfigs) {
    return false;
  }

  CustomDisplayConfigListPayload request = {};
  request.count = static_cast<uint32_t>(configs.size());
  for (size_t i = 0; i < configs.size(); ++i) {
    if (!IsValidConfig(configs[i])) {
      return false;
    }
    request.configs[i].width = static_cast<uint32_t>(configs[i].width);
    request.configs[i].height = static_cast<uint32_t>(configs[i].height);
    request.configs[i].refresh_rate =
        static_cast<uint32_t>(configs[i].refresh_rate);
  }

  std::lock_guard<std::mutex> lock(control_mutex_);
  ControlConnection connection{this};
  if (!EnsureConnectedLocked()) {
    return false;
  }

  BoolResponsePayload response = {};
  if (!ExchangeRawLocked(kMsgSetCustomDisplayConfigs, &request,
                         sizeof(request), kMsgBoolResp, &response,
                         sizeof(response))) {
    return false;
  }

  success = response.ok != 0;
  return true;
}

bool DesktopServiceInputClient::RestoreDisplayConfiguration(
    const std::vector<DISPLAYCONFIG_PATH_INFO>& paths,
    const std::vector<DISPLAYCONFIG_MODE_INFO>& modes, LONG& status, bool persist) {
  static_assert(sizeof(DISPLAYCONFIG_PATH_INFO) == 72, "Windows display path ABI");
  static_assert(sizeof(DISPLAYCONFIG_MODE_INFO) == 64, "Windows display mode ABI");
  status = ERROR_GEN_FAILURE;
  if (paths.empty() || modes.empty() ||
      paths.size() > kMaxMessageSize / sizeof(paths[0]) ||
      modes.size() > kMaxMessageSize / sizeof(modes[0])) return false;
  const size_t path_bytes = paths.size() * sizeof(paths[0]);
  const size_t mode_bytes = modes.size() * sizeof(modes[0]);
  const uint32_t counts[] = {static_cast<uint32_t>(paths.size()),
                            static_cast<uint32_t>(modes.size())};
  const size_t payload_size = sizeof(counts) + path_bytes + mode_bytes;
  if (sizeof(MsgHeader) + payload_size > kMaxMessageSize) return false;
  std::vector<uint8_t> payload(payload_size);
  memcpy(payload.data(), counts, sizeof(counts));
  memcpy(payload.data() + sizeof(counts), paths.data(), path_bytes);
  memcpy(payload.data() + sizeof(counts) + path_bytes, modes.data(), mode_bytes);
  std::lock_guard<std::mutex> lock(control_mutex_);
  ControlConnection connection{this};
  if (!EnsureConnectedLocked()) return false;
  uint32_t response = ERROR_GEN_FAILURE;
  if (!ExchangeRawLocked(persist ? kMsgRestoreDisplayConfig : kMsgRestoreTemporaryDisplayConfig, payload.data(),
                        static_cast<uint32_t>(payload.size()),
                        persist ? kMsgRestoreDisplayConfigResp : kMsgRestoreTemporaryDisplayConfigResp, &response,
                        sizeof(response), 5000)) return false;
  status = static_cast<LONG>(response);
  return true;
}

void DesktopServiceInputClient::Close() {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  if (direct_input_) {
    direct_input_->stop();
    return;
  }
#endif
  std::thread input_thread;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    stop_requested_ = true;
    service_available_ = false;
    input_connected_ = false;
    input_queue_.clear();
    if (interrupt_event_) SetEvent(interrupt_event_);
    input_cv_.notify_all();
    if (input_thread_.joinable()) {
      input_thread = std::move(input_thread_);
    }
  }
  if (input_thread.joinable()) input_thread.join();
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  CloseWindowPipe();
#endif
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (interrupt_event_) CloseHandle(interrupt_event_);
    interrupt_event_ = nullptr;
  }
  std::lock_guard<std::mutex> lock(control_mutex_);
  ClosePipeLocked();
}

bool DesktopServiceInputClient::StartInputThreadLocked() {
  if (input_thread_.joinable()) return true;
  interrupt_event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!interrupt_event_) return false;
  HANDLE write_event = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!write_event) {
    CloseHandle(interrupt_event_);
    interrupt_event_ = nullptr;
    return false;
  }
  stop_requested_ = false;
  try {
    input_thread_ = std::thread(&DesktopServiceInputClient::InputLoop, this,
                                 write_event);
  } catch (...) {
    CloseHandle(write_event);
    CloseHandle(interrupt_event_);
    interrupt_event_ = nullptr;
    return false;
  }
  return true;
}

bool DesktopServiceInputClient::EnqueueLocked(const void* data, uint32_t size) {
  if (!input_connected_) return false;
  const bool wake = input_queue_.empty();
  const auto* bytes = static_cast<const uint8_t*>(data);
  input_queue_.emplace_back(bytes, bytes + size);
  if (wake) input_cv_.notify_one();
  return true;
}

void DesktopServiceInputClient::InputLoop(HANDLE write_event) {
  HANDLE input_pipe = INVALID_HANDLE_VALUE;
  bool failure_reported = false;
  std::unique_lock<std::mutex> lock(mutex_);
  for (;;) {
    if (stop_requested_) break;
    if (!service_available_ || reset_requested_) {
      input_connected_ = false;
      input_queue_.clear();
      if (input_pipe != INVALID_HANDLE_VALUE) CloseHandle(input_pipe);
      input_pipe = INVALID_HANDLE_VALUE;
      ResetEvent(interrupt_event_);
      reset_requested_ = false;
      input_cv_.wait(lock, [this] { return stop_requested_ || service_available_; });
      continue;
    }
    if (input_pipe == INVALID_HANDLE_VALUE) {
      lock.unlock();
      input_pipe = TryConnect();
      lock.lock();
      if (stop_requested_ || !service_available_ || reset_requested_) continue;
      input_connected_ = input_pipe != INVALID_HANDLE_VALUE;
      if (!input_connected_) {
        input_cv_.wait_for(lock, std::chrono::milliseconds(250), [this] {
          return stop_requested_ || !service_available_;
        });
      }
      continue;
    }
    if (input_queue_.empty()) {
      input_cv_.wait(lock, [this] {
        return stop_requested_ || !service_available_ || !input_queue_.empty() ||
               reset_requested_;
      });
      continue;
    }
    auto packet = std::move(input_queue_.front());
    input_queue_.pop_front();
    lock.unlock();
    const bool ok = WriteMessage(input_pipe, write_event, interrupt_event_,
                                 packet.data(), static_cast<uint32_t>(packet.size()));
    lock.lock();
    if (!ok) {
      // 不重放结果不确定的输入，避免重复点击或跨连接执行旧输入。
      input_connected_ = false;
      input_queue_.clear();
      CloseHandle(input_pipe);
      input_pipe = INVALID_HANDLE_VALUE;
      if (!failure_reported) {
        CPPLOG_WARN("service_input", "Input pipe write failed; reconnecting");
        failure_reported = true;
      }
      input_cv_.wait_for(lock, std::chrono::milliseconds(250), [this] {
        return stop_requested_ || !service_available_;
      });
    } else {
      failure_reported = false;
    }
  }
  input_connected_ = false;
  input_queue_.clear();
  lock.unlock();
  if (input_pipe != INVALID_HANDLE_VALUE) CloseHandle(input_pipe);
  CloseHandle(write_event);
}

HANDLE DesktopServiceInputClient::TryConnect() {
  HANDLE pipe = CreateFileW(pipe_name_.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                            nullptr, OPEN_EXISTING, FILE_FLAG_OVERLAPPED,
                            nullptr);
  if (pipe == INVALID_HANDLE_VALUE) {
    const DWORD err = GetLastError();
    if (err == ERROR_PIPE_BUSY &&
        WaitNamedPipeW(pipe_name_.c_str(), kConnectBusyWaitMs)) {
      pipe = CreateFileW(pipe_name_.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                         nullptr, OPEN_EXISTING, FILE_FLAG_OVERLAPPED,
                         nullptr);
    }
  }

  if (pipe == INVALID_HANDLE_VALUE) {
    return INVALID_HANDLE_VALUE;
  }

  DWORD mode = PIPE_READMODE_MESSAGE;
  if (!SetNamedPipeHandleState(pipe, &mode, nullptr, nullptr)) {
    CloseHandle(pipe);
    return INVALID_HANDLE_VALUE;
  }

  return pipe;
}

bool DesktopServiceInputClient::EnsureConnectedLocked() {
#ifdef CLOUDPLAYPLUS_DIRECT_INPUT
  // Callers already implement local display operations when no service
  // transport is selected. SYSTEM needs no privilege-forwarding round trip.
  if (direct_input_) return false;
#endif
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!service_available_ || stop_requested_) {
      ClosePipeLocked();
      return false;
    }
  }
  if (pipe_ != INVALID_HANDLE_VALUE) {
    return true;
  }

  HANDLE pipe = TryConnect();
  if (pipe != INVALID_HANDLE_VALUE) {
    pipe_ = pipe;
    control_write_event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    control_read_event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!control_write_event_ || !control_read_event_) {
      ClosePipeLocked();
      return false;
    }
    return true;
  }
  return false;
}

bool DesktopServiceInputClient::SendRawLocked(const void* data, uint32_t size) {
  if (!WriteMessage(pipe_, control_write_event_, nullptr, data, size)) {
    ClosePipeLocked();
    return false;
  }
  return true;
}

bool DesktopServiceInputClient::ExchangeRawLocked(uint32_t type,
                                                  const void* payload,
                                                  uint32_t payload_size,
                                                  uint32_t expected_type,
                                                  void* response,
                                                  uint32_t response_size,
                                                  DWORD timeout_ms) {
  const uint32_t seq = next_seq_++;
  if (next_seq_ == 0) {
    next_seq_ = 1;
  }

  std::vector<uint8_t> request(sizeof(MsgHeader) + payload_size);
  MsgHeader header = {};
  header.type = type;
  header.payload_size = payload_size;
  header.seq = seq;
  memcpy(request.data(), &header, sizeof(header));
  if (payload_size > 0 && payload != nullptr) {
    memcpy(request.data() + sizeof(header), payload, payload_size);
  }

  if (!SendRawLocked(request.data(), static_cast<uint32_t>(request.size()))) {
    return false;
  }

  std::vector<uint8_t> response_data;
  if (!ReadRawLocked(response_data, timeout_ms) ||
      response_data.size() < sizeof(MsgHeader)) {
    return false;
  }

  MsgHeader response_header = {};
  memcpy(&response_header, response_data.data(), sizeof(response_header));
  const uint32_t actual_payload_size =
      static_cast<uint32_t>(response_data.size() - sizeof(MsgHeader));

  if (response_header.seq != seq ||
      response_header.payload_size != actual_payload_size ||
      response_header.type == kMsgErrorResp ||
      response_header.type != expected_type ||
      response_header.payload_size != response_size) {
    return false;
  }

  memcpy(response, response_data.data() + sizeof(MsgHeader), response_size);
  return true;
}

bool DesktopServiceInputClient::ReadRawLocked(std::vector<uint8_t>& data,
                                             DWORD timeout_ms) {
  data.resize(kMaxMessageSize);

  OVERLAPPED overlapped = {};
  overlapped.hEvent = control_read_event_;
  ResetEvent(control_read_event_);

  DWORD bytes_read = 0;
  BOOL ok = ReadFile(pipe_, data.data(), static_cast<DWORD>(data.size()),
                     &bytes_read, &overlapped);
  if (!ok) {
    const DWORD err = GetLastError();
    if (err == ERROR_IO_PENDING) {
      if (!CompleteIo(pipe_, overlapped, timeout_ms, nullptr, bytes_read)) {
        ClosePipeLocked();
        return false;
      }
    } else {
      ClosePipeLocked();
      return false;
    }
  }

  if (bytes_read == 0) {
    ClosePipeLocked();
    return false;
  }

  data.resize(bytes_read);
  return true;
}

bool DesktopServiceInputClient::SendKeyboardLocked(const KEYBDINPUT& input) {
  uint8_t buffer[sizeof(MsgHeader) + sizeof(KeyboardInputPayload)] = {};

  MsgHeader header = {};
  header.type = kMsgKeyInput;
  header.payload_size = sizeof(KeyboardInputPayload);
  header.seq = 0;

  KeyboardInputPayload payload = {};
  payload.vk = input.wVk;
  payload.scan_code = input.wScan;
  payload.flags = input.dwFlags;

  memcpy(buffer, &header, sizeof(header));
  memcpy(buffer + sizeof(header), &payload, sizeof(payload));
  return EnqueueLocked(buffer, sizeof(buffer));
}

bool DesktopServiceInputClient::SendMouseLocked(const MOUSEINPUT& input) {
  uint8_t buffer[sizeof(MsgHeader) + sizeof(MouseInputPayload)] = {};

  MsgHeader header = {};
  header.type = kMsgMouseInput;
  header.payload_size = sizeof(MouseInputPayload);
  header.seq = 0;

  MouseInputPayload payload = {};
  payload.dx = input.dx;
  payload.dy = input.dy;
  payload.flags = input.dwFlags;
  payload.data = static_cast<int32_t>(input.mouseData);

  memcpy(buffer, &header, sizeof(header));
  memcpy(buffer + sizeof(header), &payload, sizeof(payload));
  return EnqueueLocked(buffer, sizeof(buffer));
}

void DesktopServiceInputClient::ClosePipeLocked() {
  if (pipe_ != INVALID_HANDLE_VALUE) {
    CloseHandle(pipe_);
    pipe_ = INVALID_HANDLE_VALUE;
  }
  if (control_write_event_) CloseHandle(control_write_event_);
  if (control_read_event_) CloseHandle(control_read_event_);
  control_write_event_ = nullptr;
  control_read_event_ = nullptr;
}

}  // namespace hardware_simulator
