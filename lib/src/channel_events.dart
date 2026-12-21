part of '../hardware_simulator_method_channel.dart';

extension _ChannelEvents on MethodChannelHardwareSimulator {
  Future<void> _receive(MethodCall call) async {
    final args = call.arguments;
    switch (call.method) {
      case 'onLinuxPointerCapture':
      case 'onLinuxPointerMotion':
        _handleLinuxPointerEvent(call);
      case 'onIPhoneMouseChanged':
        if (args
            case {'available': bool available, 'assistive': bool assistive}) {
          _iPhoneMouseChanges.add(
              (available: available, assistive: assistive, position: null));
        }
      case 'onIPhoneMousePosition':
        if (args case {'x': num x, 'y': num y}) {
          _iPhoneMouseChanges.add((
            available: true,
            assistive: true,
            position: Offset(x.toDouble(), y.toDouble())
          ));
        }
      case 'onMacOSSystemShortcut':
        if (args is Map) {
          _systemShortcutEvents.add(Map<String, dynamic>.from(args));
        }
      case 'onGamepadRumble':
        if (args
            case {
              'id': int id,
              'token': int token,
              'low': int low,
              'high': int high
            }) {
          _rumbleEvents.add(GamepadRumbleEvent(id, token, low, high));
        }
      case 'onCursorMoved':
      case 'onCursorScroll':
        if (args case {'dx': num dx, 'dy': num dy}) {
          dispatchPair(
              call.method == 'onCursorMoved'
                  ? cursorMovedCallbacks
                  : cursorWheelCallbacks,
              dx.toDouble(),
              dy.toDouble());
        }
      case 'onCursorButton':
      case 'onKeyboardButton':
        if (args case {'buttonId': int button, 'isDown': bool down}) {
          dispatchPair(
              call.method == 'onCursorButton'
                  ? cursorPressedCallbacks
                  : keyBoardPressedCallbacks,
              button,
              down);
        }
      case 'onKeyBlocked':
        if (args case {'keyCode': int key, 'isDown': bool down}) {
          dispatchPair(keyBlockedCallbacks, key, down);
        }
      case 'onTrackpadScroll':
        if (args is Map) {
          final event = TrackpadScrollEvent(
            x: _asDouble(args['x']),
            y: _asDouble(args['y']),
            deltaX: _asDouble(args['dx']),
            deltaY: _asDouble(args['dy']),
            phase: _trackpadScrollPhase(args['phase']),
            isMomentum: args['isMomentum'] == true,
          );
          for (final callback in trackpadScrollCallbacks.toList()) {
            callback(event);
          }
        }
      case 'onMacOSGlobeKeyProbe':
        if (args is Map) {
          for (final callback in macOSGlobeKeyProbeCallbacks.toList()) {
            callback();
          }
        }
      case 'onMacOSGlobeKeyProbeStatus':
        if (args is Map) {
          final armed = args['armed'] == true;
          for (final callback in macOSGlobeKeyProbeStatusCallbacks.toList()) {
            callback(armed);
          }
        }
      case 'onTextInputDecision':
      case 'onWindowsTextInputDecision':
        if (args is Map) {
          final decision = TextInputDecision.fromMap(args);
          for (final callback in textInputDecisionCallbacks.toList()) {
            callback(decision);
          }
        }
      case 'onCursorImageMessage':
        if (args
            case {
              'callbackID': int id,
              'message': int message,
              'msg_info': int info,
              'cursorImage': Uint8List image
            }) {
          cursorImageCallbacks[id]?.call(message, info, image);
        }
      case 'onCursorPositionMessage':
        if (args
            case {
              'callbackID': int id,
              'message': int message,
              'screenId': int screen,
              'xPercent': num x,
              'yPercent': num y
            }) {
          cursorPositionCallbacks[id]
              ?.call(message, screen, x.toDouble(), y.toDouble());
        }
      case 'onDisplayCountChanged':
        if (args case {'callbackID': int id, 'displayCount': int count}) {
          displayCountCallbacks[id]?.call(count);
        }
    }
  }

  void _handleLinuxPointerEvent(MethodCall call) {
    final args = call.arguments;
    if (args is! Map ||
        !_linuxCaptureRequested ||
        args['generation'] != _linuxCaptureGeneration) {
      return;
    }
    if (call.method == 'onLinuxPointerCapture' && args['locked'] is bool) {
      _linuxCaptureConfirmed = args['locked'] == true;
      _pointerCaptureChanges.add(_linuxCaptureConfirmed);
    } else if (call.method == 'onLinuxPointerMotion' &&
        _linuxCaptureConfirmed &&
        args['dx'] is num &&
        args['dy'] is num) {
      dispatchPair(cursorMovedCallbacks, (args['dx'] as num).toDouble(),
          (args['dy'] as num).toDouble());
    }
  }

  double _asDouble(Object? value) {
    return value is num ? value.toDouble() : 0;
  }

  TrackpadScrollPhase _trackpadScrollPhase(Object? value) {
    return switch (value) {
      'mayBegin' => TrackpadScrollPhase.mayBegin,
      'began' => TrackpadScrollPhase.began,
      'changed' => TrackpadScrollPhase.changed,
      'stationary' => TrackpadScrollPhase.stationary,
      'ended' => TrackpadScrollPhase.ended,
      'cancelled' => TrackpadScrollPhase.cancelled,
      _ => TrackpadScrollPhase.none,
    };
  }
}
