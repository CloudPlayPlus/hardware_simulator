@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:hardware_simulator/hardware_simulator_web.dart';
import 'package:web/web.dart' as web;

void main() {
  test('Web keeps capture local and preserves unsupported defaults', () async {
    final plugin = HardwareSimulatorPluginWeb();
    expect(await plugin.getMonitorCount(), 1);
    expect(await plugin.getPlatformVersion(), web.window.navigator.userAgent);
    expect(await plugin.startTrackpadScrollCapture(), false);
    expect(await plugin.prepareLinuxTextInput(), 0);
    await expectLater(
        plugin.performKeyEvent(65, true), throwsUnimplementedError);
    final buttons = <(int, bool)>[];
    void record(int id, bool down) => buttons.add((id, down));
    plugin.addCursorPressed(record);
    void click() {
      for (final name in ['mousedown', 'mouseup']) {
        web.document
            .dispatchEvent(web.MouseEvent(name, web.MouseEventInit(button: 2)));
      }
    }

    click();
    plugin.removeCursorPressed(record);
    click();
    expect(buttons, [(3, true), (3, false)]);
  });
}
