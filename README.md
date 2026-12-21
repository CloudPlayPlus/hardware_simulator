# hardware_simulator

This plugin simulates mouse & keyboard input. See the [channel contract](docs/channel-contract.md) and [design document](docs/hardware_simulator-design.md).

Current it supports to simulate: mouse & keyboard for Windows/macOS/Linux (Linux mouse and keyboard use uinput; monitor geometry still uses X11/XWayland). XBOX Game Controller for windows. See the example for details.

Linux uinput permission setup:

```bash
./scripts/setup_linux_input_permissions.sh
```

Log out and back in after adding your user to the `input` group.

Any pull request is welcome. It is designed for https://github.com/zhuhaichao518/cloudplayplus_stone.

## Android 捕获鼠标分发

Android 11+ 在 `lockCursor` 时对 content View 请求
`requestUnbufferedDispatch(SOURCE_CLASS_TRACKBALL)`，减少捕获鼠标事件等待帧调度的时间。
请求在 View attach 后生效；解锁或插件脱离时移除 attach 监听并恢复默认分发。
旧版 Android 保持默认分发，不改变触摸 source class 或 MethodChannel。
移动回调按事件来源选择轴：捕获鼠标使用 `AXIS_X/Y`，捕获触摸板使用
`AXIS_RELATIVE_X/Y`，并累加该事件全部历史样本与当前位移后发送一次。
零位移不切换坐标轴，不跨回调重放，也不新增等待或平滑。
真机验证需覆盖捕获移动、点击/滚轮、解锁后本地鼠标、退出并重新进入远控。
红米实测与剩余长尾跟踪见
[CloudPlayPlus #1000](https://github.com/CloudPlayPlus/cloudplayplus/issues/1000)。

## macOS 输入源回归

仅保留 `input_source_chord_harness.swift`（Fn/Control+Space和事件配对）与
`input_source_safety_harness.swift`（mock映射的启动失败/所有权/恢复）。MethodChannel保留必要接口回归。
真实跨进程输入、签名测试App及其启动脚本属于本地调研工具，不随插件维护或交付。
原生接管由 `MacOSInputCaptureRegistry` 按ID注册/替换/注销，handler同步决定消费/放行。
无新增周期检查或进程外助手；正常运行不记录逐键或逐次切源日志，仅保留状态与失败诊断。

## macOS 原生触摸

`prepareMacOSNativeTouch(owner, screenId)` 只在 macOS 27+ 准备虚拟 HID；`screenId` 是真实
CGDirectDisplayID，`owner` 为 Session ID。需要辅助功能与已获 Apple 授权的 HID entitlement/profile。
初始化失败返回 false，主应用通过既有 DataChannel 能力声明回退鼠标。26 及以下不创建设备。
`sendMacOSNativeTouch` 接收 normalized 坐标和 down/move/up，`resetMacOSNativeTouch` 释放本会话触点，
`dispose: true` 同时销毁设备。它们共享私有串行队列；正常逐帧输入不打印日志。

纯报告/释放/26 系统门槛回归（不向系统注入触点）：

```bash
xcrun swiftc -D CPP_LOG_AVAILABLE macos/Classes/Touch/MacOSTouchContacts.swift \
  macos/Classes/Touch/MacOSNativeTouch.swift test/macos/native_touch_harness.swift \
  -o /tmp/cloudplayplus-native-touch-test
/tmp/cloudplayplus-native-touch-test
flutter test test/macos_native_touch_channel_test.dart
```

27 的真实 AppKit 接收及 Store 沙箱支持仍需分别实机验收；编译和 HID 创建不代表触控可用。

## Windows 输入管道测试

无需 Flutter 或 SYSTEM 权限，不会注入真实键鼠事件：

```powershell
cmake -S windows/test -B build-input -A x64
cmake --build build-input --config Release
ctest --test-dir build-input -C Release --output-on-failure --timeout 30
```

服务输入由专用发送线程按序写入，调用成功表示已入队。键鼠、触摸和笔的
原始事件全部逐条保留，不合并、不累加、不节流。配置请求使用独立的短期
连接。管道故障会丢弃未发送队列并后台重连，不重放送达结果不确定的输入。

## Linux 输入回归

在 CloudPlayPlus 主仓已完成 Linux 构建配置后运行：

```bash
cmake -S linux -B build/linux/x64/release -DHARDWARE_SIMULATOR_INPUT_TESTS=ON
cmake --build build/linux/x64/release --target linux_input_test
./build/linux/x64/release/plugins/hardware_simulator/linux_input_test
```

测试拦截 libevdev 的设备创建与写入，不会向桌面注入真实输入；覆盖键码映射、
重复按下、权限失败重试、释放失败重试，以及两轴滚轮余量与相对/绝对设备切换。
原生 Wayland/X11 应用中的实际输入仍需远控实机验收。

焦点观察通过独立的 AT-SPI D-Bus 连接注册。Linux 主机的总线不可用或掉线时，
只停用远程文本框的自动键盘提示；远控输入和手动键盘仍可用。新远控会话可在总线
恢复后重新注册焦点观察。

在已安装 `libatspi2.0-dev` 的环境下运行焦点观察回归：

```bash
cmake --build build/linux/x64/release --target linux_edit_focus_test
python3 plugins/hardware_simulator/linux/test/run_isolated_dbus_test.py -- \
  build/linux/x64/release/plugins/hardware_simulator/linux_edit_focus_test
```

通过同一脚本启动其他无桌面 D-Bus 测试。脚本为每次运行分配临时
`XDG_RUNTIME_DIR` 和独立会话总线，退出或超时时会清理测试进程组。
IBus 回归脚本 `run_ibus_test.sh` 会自动使用该环境。

### Linux Viewer pointer capture

Build dependencies: `libxi-dev`, `libwayland-dev`, `wayland-protocols` (and
`wayland-scanner`). The runtime backend follows the GTK display, including X11
for an XWayland window. No evdev/root access is required for Viewer capture.

Use the shared `lockCursor` / `unlockCursor` methods, `addCursorMoved`, and
`pointerCaptureChanges` (native confirmed/revoked state). The plugin owns Linux
request generations and ignores stale events and motion before confirmation.
Unlock cancels pending activation as well as active capture.
`unlockCursorAndReseed` uses a view-local position: X11 warps after releasing the
grab; Wayland commits a cursor position hint before releasing the lock. The
compositor may ignore the hint; this is not arbitrary global cursor warping.

The native integration test requires an **isolated** display (it injects input):
configure with `HARDWARE_SIMULATOR_POINTER_TESTS=ON`, build
`linux_pointer_capture_test`, then run with `GDK_BACKEND=x11 DISPLAY=<Xvfb>` or
`GDK_BACKEND=wayland WAYLAND_DISPLAY=<nested-Weston> DISPLAY=<Weston's Xvfb>`.
The latter uses Weston's X11 backend with kiosk shell. It checks activation,
relative movement, buttons/wheel, generation isolation, release and unmap.
Nested Wayland uses alternating motion because the parent X11 backend clips at
its screen edge; this does not replace physical GNOME/KDE game testing.
