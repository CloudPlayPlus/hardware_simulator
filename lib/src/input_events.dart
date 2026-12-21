part of '../hardware_simulator_platform_interface.dart';

typedef IPhoneMouseEvent = ({bool available, bool assistive, Offset? position});
typedef CursorMovedCallback = void Function(double x, double y);
typedef CursorPressedCallback = void Function(int button, bool isDown);
typedef KeyboardPressedCallback = void Function(int button, bool isDown);
typedef KeyBlockedCallback = void Function(int keyCode, bool isDown);
typedef CursorWheelCallback = void Function(double deltaX, double deltaY);
typedef TrackpadScrollCallback = void Function(TrackpadScrollEvent event);
typedef MacOSGlobeKeyProbeCallback = void Function();
typedef MacOSGlobeKeyProbeStatusCallback = void Function(bool armed);
typedef TextInputDecisionCallback = void Function(
  TextInputDecision decision,
);
@Deprecated('Use TextInputDecisionCallback instead.')
typedef WindowsTextInputDecisionCallback = TextInputDecisionCallback;
typedef CursorImageUpdatedCallback = void Function(
    int message, int messageInfo, Uint8List cursorImage);
typedef CursorPositionUpdatedCallback = void Function(
    int message, int screenId, double xPercent, double yPercent);
typedef DisplayCountChangedCallback = void Function(int displayCount);

/// Platform-independent lifecycle for a native precision trackpad gesture.
enum TrackpadScrollPhase {
  none,
  mayBegin,
  began,
  changed,
  stationary,
  ended,
  cancelled,
}

/// A precision trackpad scroll event captured by the platform embedder.
///
/// [x] and [y] use Flutter view coordinates. Deltas use page direction:
/// positive x scrolls right and positive y scrolls down. Every platform
/// implementation normalizes its native convention to this contract. The
/// resulting page direction follows the user's platform scroll-direction
/// preference.
@immutable
class TrackpadScrollEvent {
  const TrackpadScrollEvent({
    required this.x,
    required this.y,
    required this.deltaX,
    required this.deltaY,
    required this.phase,
    required this.isMomentum,
  });

  final double x;
  final double y;
  final double deltaX;
  final double deltaY;
  final TrackpadScrollPhase phase;
  final bool isMomentum;
}

/// 远端主鼠标、触摸或笔抬起后，Host 原生可访问性 API 给出的软件盘决策。
///
/// [active] 为 true 时应弹出软件盘，否则应收起。[secure] 只在 UIA 明确判断
/// 当前可编辑控件是否为密码框时取 true 或 false；无法确认或 [active] 为 false
/// 时为 null。[editFocusRequestId] 原样返回触发检查的 Dart 请求标识。
@immutable
class TextInputDecision {
  const TextInputDecision({
    required this.active,
    required this.secure,
    this.editFocusRequestId,
  });

  factory TextInputDecision.fromMap(Map<Object?, Object?> map) {
    final active = map['active'] == true;
    final secure = map['secure'];
    return TextInputDecision(
      active: active,
      secure: active && secure is bool ? secure : null,
      editFocusRequestId: map['editFocusRequestId'] is int
          ? map['editFocusRequestId'] as int
          : null,
    );
  }

  final bool active;
  final bool? secure;
  final int? editFocusRequestId;
}

@Deprecated('Use TextInputDecision instead.')
typedef WindowsTextInputDecision = TextInputDecision;

class GamepadRumbleEvent {
  const GamepadRumbleEvent(
      this.controllerId, this.token, this.lowFrequency, this.highFrequency);
  final int controllerId;
  final int token;
  final int lowFrequency;
  final int highFrequency;
}
