#pragma once
#include <windows.h>
#include "repeat_monitor.h"

namespace hardware_simulator {

typedef HSYNTHETICPOINTERDEVICE(WINAPI* PFN_CreateSyntheticPointerDevice)(POINTER_INPUT_TYPE pointerType, ULONG maxCount, POINTER_FEEDBACK_MODE mode);
typedef BOOL(WINAPI* PFN_InjectSyntheticPointerInput)(HSYNTHETICPOINTERDEVICE device, CONST POINTER_TYPE_INFO* pointerInfo, UINT32 count);
typedef VOID(WINAPI* PFN_DestroySyntheticPointerDevice)(HSYNTHETICPOINTERDEVICE device);

class TouchPenController {
 public:
  TouchPenController(std::recursive_mutex& mutex, RepeatState& state)
      : mutex_(mutex), state_(state) {}
  ~TouchPenController();
  void RefreshPen(RepeatState::Clock::time_point now);
  bool ClearPen();
  void performTouchEvent(int screenId, double x, double y, uint32_t touchId, bool isDown, bool isRepeat = false);
  void performTouchMove(int screenId, double x, double y, uint32_t touchId);
  void performPenEvent(int screenId, double x, double y, bool isDown, bool hasButton, double pressure, double rotation, double tilt);
  void performPenMove(int screenId, double x, double y, bool hasButton, double pressure, double rotation, double tilt);
  void performPenHover(int screenId, double x, double y);

 private:
  std::recursive_mutex& mutex_;
  RepeatState& state_;
  void clearPenEdgeTriggeredFlags();
  bool hasActivePenPointer();
  bool hasHoverOnlyPenPointer();
  void clearActivePenPointer();
  void recordPenInputAfterSend();
  bool initTouchAPI();
  bool createTouchDevice();
  void destroyTouchDevice();
  bool createPenDevice();
  void destroyPenDevice();
  bool sendTouchInput();
  void send_touch_input();
  bool sendPenInput();
  void send_pen_input();
  PFN_CreateSyntheticPointerDevice fnCreateSyntheticPointerDevice = nullptr;
  PFN_InjectSyntheticPointerInput fnInjectSyntheticPointerInput = nullptr;
  PFN_DestroySyntheticPointerDevice fnDestroySyntheticPointerDevice = nullptr;

  HSYNTHETICPOINTERDEVICE touchDevice_ = nullptr;
  POINTER_TYPE_INFO touchInfo_[10] = {};
  UINT32 activeTouchSlots_ = 0;

  HSYNTHETICPOINTERDEVICE penDevice_ = nullptr;
  POINTER_TYPE_INFO penInfo_ = {};
  std::chrono::steady_clock::time_point last_pen_input_time_;
  std::chrono::steady_clock::time_point last_pen_refresh_time_;
};

}  // namespace hardware_simulator
