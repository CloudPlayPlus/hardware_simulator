# macOS 重构 M0 行为基线

2026-12-21 核对。插件 `refactor/hardware-simulator` 起点为 `f9c3d2d`，与当日插件 main 一致。CloudPlayPlus main `56bdd62b` 已引用该版本。下列调用点以主仓 main 为准，插件路径相对本仓。

## M1 迁移前必须保留的行为

| 入口 | 当前行为 |
|---|---|
| `lib/hardware_simulator.dart` 的 `HWKeyboard.performKeyEvent` | 公开方法返回 void，不等待平台。下层 `MethodChannelHardwareSimulator.performKeyEvent` 返回 Future<void>，等待 `hardware_simulator` 上的 `KeyPress` 回复。参数为 Windows VK 整数 `code` 和布尔 `isDown`，没有 peer 标识。 |
| `macos/Classes/HardwareSimulatorPlugin.swift` 的 `handle` 和 `PerformKeyEvent` | 参数不合法回 `BAD_ARGS`。合法调用立即回 nil，未映射 VK 也回 nil 且不投递。映射成功后由串行队列异步执行，回复不能证明系统已收到事件。 |
| `handleKeyDown` / `handleKeyUp` | 先更新 activeKeyMacCodes，再从剩余集合计算 flags。重复 down 忽略，未持有的 up 仍投递。远控忽略 postKey 的失败返回。Caps Lock 单独处理。正常键走 keyDown/keyUp，postKey 还会通过 hostFlags 处理 Ctrl + 方向键。 |
| 自动重复与 `clearAllPressedEvents` | 新的有效按下先停旧重复，再判断能否重复。计时器在同一队列核对 VK 映射。全局清理先清空集合、停止重复，再逐键发 up，最后主线程回 nil。字典遍历没有约定释放顺序。 |
| 主仓 `rd_host_peer_session.dart:170,1271–1339,3839–3871` | 各会话记录持键和按钮，由 RdHostPhysicalInputOwnership 合并首按末放。释放本会话时普通键先于列出的修饰键，随后处理按钮。断连不能替换为全局清理。触点另行重置。 |
| 主仓 `macos/Runner/MacSkydiveBar.swift:636–697` | SkydiveKeyboard 使用独立 privateState 和 held。经 macKeyCode 映射，按下一状态计算 keyboardFlagsForPressedKeyCodes，postKey 成功后才更新 held，不启用重复。析构逆序释放。Delete 特判留在调用方。文本要求未持键、目标检查通过且最多 20 个 UTF-16 单元，再调用 performMacOSTextInput。 |

## Runner 与 Book 对照

- 主仓 `macos/Runner/MainFlutterWindow.swift:171,452–472` 依赖四个静态入口。streamDisplayUpdater 在主线程取得实例快照，返回的闭包区分未持有屏幕（nil）和操作失败（false）。screenCaptureCursorSeedDidChange 和 screenCaptureCursorSeedProducerDidChange 在主线程通知所有存活实例。registerForLoginWindow 保留 DMG 编译条件。
- Book `bb97805` 的 `src/design/client/macos_unattended.md:37–42` 与 MacInputSession 一致。登录窗口键鼠使用 combinedSessionState，主线程读取 AppKit 位置并翻转 Y，失败不创建空事件。桌面鼠标用 HID，键盘用 privateState。
- 同版本 `src/design/client/remote_desktop/macos_input_source_routing.md` 约定捕获资格、Fn/Globe 配对、Caps 到 F20 的临时映射和恢复。结束 Viewer 捕获不能代替 Host 松键。
- 同目录 `skydive.md` 规定撤权、断开等情况下释放本次输入。其 Windows 投递说明不适用于 Mac。Mac 静态调用、失败时的集合更新及远控首按末放以本次源码核对为依据。独立集合不保证两个来源同时持有同一系统键时互不干扰。

## 验证记录

macOS 27.0.1，Xcode 27.2，Flutter 3.41.6，Dart 3.11.4。

- 插件 `flutter test --no-pub` 通过 31 项，跳过 1 项 Windows 专用测试。新增测试记录 KeyPress 大小写、按下与释放参数及等待回复行为。
- example 的 Debug RunnerTests 通过 50 项。先在插件执行 `flutter pub get`，再于 `example/macos` 执行 `pod install`。本机 Xcode 不支持默认 10.14，首次构建还缺 Flutter 文件列表。仅本次构建使用以下命令，工程配置保持原样。

```sh
touch Flutter/ephemeral/Flutter{Inputs,Outputs}.xcfilelist
xcodebuild test -workspace Runner.xcworkspace -scheme Runner -configuration Debug \
  -destination 'platform=macOS' MACOSX_DEPLOYMENT_TARGET=13.0 CODE_SIGNING_ALLOWED=NO
```

- 新增 RunnerTests 通过实例级 DEBUG 回调截取 postKey 前的参数，不向系统发送组合键。左 Win↓、A↓、重复 A↓、A↑、左 Win↑ 得到 Mac 键码 0x37、0、0、0x37，前三次带 Command，最后一次为空。清理回复后检查序列。另测缺少 isDown 返回 BAD_ARGS。
- `test/macos` 的 8 个 Swift harness 均通过。7 个按 macos-virtual-display 工作流编译，input_source_safety 链接 Debug 插件和 FlutterMacOS，使用模拟映射，在沙箱外复跑通过。
- 主仓权限测试 64 项通过。执行目录为本地 `6c174b4b`，其权限测试及 rd_host_peer_session.dart 与 main 一致，插件指针 `c15682e1` 与 `f9c3d2d` 文件树一致。共享持键和按钮用例验证所有权对象，未模拟双端真实断线。
- `flutter analyze --no-pub` 未通过，271 条 info 和 2 条 warning。警告位于 example 的 fps_game_example.dart:4 和 main.dart:61，本次修改的 Dart 测试无诊断。
- 未验证实际 CGEvent 投递、长按时序、Skydive 与远控交替操作、真实登录窗口和发行变体。上述测试仅作为迁移前基线。
