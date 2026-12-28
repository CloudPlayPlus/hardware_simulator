#include "../service/desktop_service_input_client.h"
#include "../include/hardware_simulator/window_mouse.h"
#include "input_dispatcher.h"
#include "input_injector.h"
#include <stdexcept>
#include <future>
#include <vector>

#define CHECK(value) do { if (!(value)) throw std::runtime_error(#value); } while (0)
namespace {
std::vector<desktop_ipc::KeyboardInput> keys;
std::vector<desktop_ipc::MouseInput> mice;
std::vector<desktop_ipc::TouchInput> touches;
std::vector<desktop_ipc::PenInput> pens;
DWORD dispatch_thread = 0;
}
namespace desktop_svc {
bool InputInjector::synchronize_desktop(bool& changed) { changed = false; return true; }
bool InputInjector::send_keyboard(const desktop_ipc::KeyboardInput& value) {
  dispatch_thread = GetCurrentThreadId(); keys.push_back(value);
  return true;
}
bool InputInjector::send_mouse(const desktop_ipc::MouseInput& value) { mice.push_back(value); return true; }
void InputInjector::send_touch(const desktop_ipc::TouchInput& value) { touches.push_back(value); }
void InputInjector::send_pen(const desktop_ipc::PenInput& value) { pens.push_back(value); }
void InputInjector::shutdown() {}
}
namespace hardware_simulator {
class DesktopServiceInputClientTestPeer {
 public:
  static void Run() {
    auto& client = DesktopServiceInputClient::Instance();
    // Production selection is the process token; only this private test peer
    // substitutes it. No command-line or Dart flag can enable the backend.
    // 独立测试管道，成功和明确拒绝都必须以回执为准，不把点击拆进桌面队列。
    client.pipe_name_ = L"\\\\.\\pipe\\cpp_window_test_" +
                        std::to_wstring(GetCurrentProcessId());
    HANDLE server = CreateNamedPipeW(client.pipe_name_.c_str(), PIPE_ACCESS_DUPLEX,
        PIPE_TYPE_MESSAGE | PIPE_READMODE_MESSAGE | PIPE_WAIT, 1, 4096, 4096, 0, nullptr);
    CHECK(server != INVALID_HANDLE_VALUE);
    client.service_available_ = true;
    auto receiver = std::async(std::launch::async, [&] {
      CHECK(ConnectNamedPipe(server, nullptr) || GetLastError() == ERROR_PIPE_CONNECTED);
      for (uint32_t i = 0; i < 4; ++i) {
        const uint32_t ok = i % 2 == 0 ? 1u : 0u;
        struct Packet { desktop_ipc::MsgHeader header; desktop_ipc::WindowInput input; } packet{};
        DWORD size = 0;
        CHECK(ReadFile(server, &packet, sizeof(packet), &size, nullptr));
        CHECK(size == sizeof(packet) && packet.header.type == desktop_ipc::MSG_WINDOW_INPUT);
        if (i < 2) {
          CHECK(packet.input.pid == 57 && packet.input.x == 123 &&
                (packet.input.flags & MOUSEEVENTF_LEFTDOWN));
        } else {
          CHECK(packet.input.flags == desktop_ipc::kWindowState && packet.input.root == 42 &&
                packet.input.pid == 57 && packet.input.recipient == 0 &&
                packet.input.data == SW_RESTORE && !packet.input.x && !packet.input.y);
        }
        uint32_t result[] = {desktop_ipc::MSG_BOOL_RESP, 4, packet.header.seq, ok};
        CHECK(WriteFile(server, result, sizeof(result), &size, nullptr));
      }
      // 同一回执对应整批，顺序及正负位移不能被合并。
      struct Moves { desktop_ipc::MsgHeader header; desktop_ipc::WindowInput input[2]; } packet{};
      DWORD size = 0;
      CHECK(ReadFile(server, &packet, sizeof(packet), &size, nullptr));
      CHECK(size == sizeof(packet) && packet.header.type == desktop_ipc::MSG_WINDOW_INPUT);
      CHECK(packet.header.payload_size == sizeof(packet.input));
      CHECK(packet.input[0].x == -11 && packet.input[1].x == 9);
      CHECK(packet.input[1].pid == 57 && packet.input[1].flags == MOUSEEVENTF_MOVE);
      uint32_t result[] = {desktop_ipc::MSG_BOOL_RESP, 4, packet.header.seq, 0};
      CHECK(WriteFile(server, result, sizeof(result), &size, nullptr));
    });
    desktop_ipc::WindowInput request{};
    request.pid = 57;
    request.x = 123;
    request.flags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE |
                    MOUSEEVENTF_VIRTUALDESK | MOUSEEVENTF_LEFTDOWN;
    CHECK(client.SendWindowRequest(request).value());
    CHECK(!client.SendWindowRequest(request).value());
    const auto restore = [] {
      return RequestWindowState(reinterpret_cast<HWND>(42), 57, nullptr, SW_RESTORE);
    };
    CHECK(restore().value());
    CHECK(!restore().value());
    const WindowTarget target{reinterpret_cast<HWND>(42), reinterpret_cast<HWND>(42), 57,
                              reinterpret_cast<HWND>(42)};
    const POINT moves[] = {{-11, 7}, {9, 2}};
    CHECK(!SendWindowMoves(target, moves, 0).value());
    CHECK(!SendWindowMoves(target, moves, 17).value());
    CHECK(!SendWindowMoves(target, moves, 2).value());
    receiver.get();
    CloseHandle(server);
    CHECK(!client.SendWindowRequest(request).value());
    client.SetServiceAvailable(false);
    CHECK(!client.SendWindowRequest(request).has_value());
    CHECK(!restore().has_value());
    CHECK(!SendWindowMoves(target, moves, 2).has_value());
    CHECK(client.input_queue_.empty());
    client.direct_input_ = std::make_unique<desktop_svc::InputDispatcher>();
    client.SetServiceAvailable(false);
    CHECK(!client.input_thread_.joinable());
    CHECK(client.pipe_ == INVALID_HANDLE_VALUE);
    INPUT key{}; key.type = INPUT_KEYBOARD; key.ki.wVk = VK_F24;
    CHECK(client.SendInputMessage(key));
    INPUT mouse{}; mouse.type = INPUT_MOUSE;
    mouse.mi.dwFlags = MOUSEEVENTF_MOVE; mouse.mi.dx = 4;
    CHECK(client.SendInputMessage(mouse));
    POINTER_TYPE_INFO touch{}; touch.type = PT_TOUCH;
    touch.touchInfo.pointerInfo.pointerId = 12;
    touch.touchInfo.pointerInfo.pointerFlags = POINTER_FLAG_UP;
    CHECK(client.SendTouchInput(&touch, 1));
    CHECK(!client.SendTouchInput(&touch, 11));
    POINTER_TYPE_INFO pen{}; pen.type = PT_PEN;
    pen.penInfo.pointerInfo.pointerFlags = POINTER_FLAG_UP;
    CHECK(client.SendPenInput(pen));
    client.Close(); // Joins worker and releases the outstanding F24.
    CHECK(dispatch_thread != 0 && dispatch_thread != GetCurrentThreadId());
    CHECK(keys.size() == 2 && keys[0].vk == VK_F24);
    CHECK(keys[1].flags == KEYEVENTF_KEYUP);
    CHECK(mice.size() == 1 && mice[0].dx == 4);
    CHECK(touches.size() == 1 && touches[0].contacts[0].pointer_id == 12);
    CHECK(pens.size() == 1);
    CHECK(client.pipe_ == INVALID_HANDLE_VALUE && !client.input_thread_.joinable());
  }
};
}
int main() { hardware_simulator::DesktopServiceInputClientTestPeer::Run(); }
