# hardware_simulator 设计文档

本文描述 hardware_simulator 的跨平台实现。文中路径相对插件根目录。客户端实际使用的版本由其子模块指针决定。

## 1. 插件在远控链路中的位置

控制端需要从本机获得输入，被控端需要把收到的操作交给本机系统。插件负责这两处平台适配。CloudPlayPlus 负责会话授权、选择控制者、网络传输、画面到目标屏幕的映射以及断线处理。插件本身没有贯穿所有方法的远端会话 ID。

```text
控制端 OS → 捕获器 → Dart 事件 → Viewer
                                  │
                            应用层远控协议
                                  ↓
被控端 OS ← 原生输入后端 ← Dart 设备接口 ← Host
     │
     └→ 光标、编辑焦点、手柄震动等反馈 → Host → 应用层按需回传
```

例如，玩家按住左键拖动时，控制端锁定指针以持续获得相对位移。被控端记录按下状态，后续移动才能形成拖动。如果连接在抬键前中断，控制端解锁只能归还本机指针，被控端还需要释放按键。这个区别决定了两端各自的退出流程。

## 2. 公共接口与通道

| 层次 | 代码入口 | 责任 |
| --- | --- | --- |
| 应用接口 | `lib/hardware_simulator.dart`、`lib/src/input_devices.dart`、`lib/src/game_controller.dart` | 提供共享键鼠、按需创建的手柄，以及捕获、显示和系统操作 |
| 平台接口 | `lib/hardware_simulator_platform_interface.dart` | 通过 `HardwareSimulatorPlatform.instance` 选择实现，定义可选能力的默认行为 |
| 原生通信 | `lib/hardware_simulator_method_channel.dart`、`lib/src/channel_events.dart` | 编码调用参数，解析反向事件，按订阅和捕获状态分发 |
| 原生实现 | 各端插件注册入口及功能模块 | 绑定引擎，选择系统 API，持有设备、监听器及线程 |
| 浏览器实现 | `lib/hardware_simulator_web.dart` | 直接使用 Pointer Lock 和 DOM 事件，绕过原生通道 |

原生平台共用双向 MethodChannel `hardware_simulator`。方法名区分大小写。例如 `HWKeyboard.performKeyEvent` 下发 `KeyPress(code, isDown)`，Android 捕获的按键则通过 `onKeyboardButton(buttonId, isDown)` 上报。应用负责两端键码语义的转换。完整字段、平台分布和返回值见[通道契约](channel-contract.md)。

**调用完成的含义取决于接口。** 部分高频键鼠接口返回 `void`，调用方无法等待原生结果。可等待的方法也可能只确认请求入队。判断功能是否可用，应优先使用能力探测、启动结果或状态事件。尤其要区分兼容空操作、明确返回失败和通道异常。

## 3. 控制端如何捕获输入

### 锁定与释放

`HardwareSimulator.lockCursor()` 在调用平台前设置 `cursorlocked`。它记录 Dart 的请求意图，不能证明系统已经授予捕获。普通退出调用 `unlockCursor()`。需要把本地指针放回画面对应位置时，桌面端可用 `unlockCursorAndReseed` 将释放和重定位交给同一次原生调用。

Linux 把请求和确认分开处理。每次锁定分配一个 `generation`，收到当前代的 `onLinuxPointerCapture(locked: true)` 后才分发该代的移动。解锁携带旧代号，并在等待原生返回前使它失效。这样，快速解锁再锁定时，迟到的移动或释放通知都不会影响新一轮捕获。可选的原生相对位移发送句柄仅适用于 Linux。

### 各端捕获边界

| 平台 | 关键行为 |
| --- | --- |
| macOS | `ViewerInputCapture` 协调捕获与映射恢复。系统快捷键接管使用 owner 和心跳 challenge，触控板滚动保留阶段和惯性标记。 |
| Windows | 捕获与窗口绑定，按注册实例管理窗口委托和订阅。被拦截的按键通过 `onKeyBlocked` 回传。 |
| Linux | `LinuxSession` 持有捕获、沉浸输入和编辑焦点对象。捕获支持情况与键鼠注入权限分别判断。 |
| Android | `PointerCapture` 绑定 Activity 的内容视图，累加一次回调内的历史样本和当前位移。配置变更保留锁定请求并解除旧绑定，显式解锁清除请求。`LockedKeyboard` 处理 TV 按键差异。 |
| iOS | `IOSMouseMonitor` 管理通知和手势，`IOSMouseCapture` 合并多只鼠标的同键状态，最后一只释放或断开才发抬键。iPhone 的悬停位置使用逻辑点。 |
| Web | 浏览器决定 Pointer Lock 是否生效。插件提供鼠标移动、按钮和滚轮捕获。 |

Android、iOS 和 Web 在此链路中承担控制端捕获。桌面端的系统级输入注入能力不能从这些平台的公共 Dart 接口推断。

## 4. 被控端如何投递输入

### 坐标和设备状态

相对移动传增量，绝对移动传目标屏幕内的比例坐标和 `screenId`，窗口内定位使用独立接口。应用先扣除视频黑边并换算到目标画面，原生端再根据本机屏幕布局映射到系统坐标。多屏桌面的原点可能为负。切屏、拔屏或分辨率变化后，应用需要重新核对画面与目标屏幕的对应关系。

按下和释放必须配对。按键重复、拖动、触点和笔悬停都会产生跨事件状态，因此原生端需要记住之前的设备和位置。三个桌面平台的处理方式如下。

**Windows**　`windows/input/` 下的键鼠注入器构造输入，`input_dispatcher.cpp` 中的 `send_input`按构建和运行环境选择服务或 Direct Input 后端。后端接受请求后立即结束本次路由，避免本地重复注入。连接不可用、启动失败或拒绝入队时才回退到本地 `SendInput`。窗口光标复位单独走本地路径。关闭服务可能丢弃待发队列，因此退出不能作为送达确认。

`WinInputRuntime` 用同一把事件锁协调状态更新、重复和释放。清理时遍历状态副本，避免发送抬键时修改正在遍历的集合。触点 ID 允许为 0，目标屏幕消失后仍可用上次位置抬起。`RuntimeLease` 管理共享运行时，末个实例退出时停止监控、恢复显示、关闭服务并销毁指针设备。

**macOS**　`macos/Classes/Input/` 中，`MacKeyMap` 转换键码，`KeyboardInjector` 持有远控按键和重复队列，`MacKeyboardEvents` 负责投递。`MouseInjector` 管理连击与拖动，`ScrollInjector` 处理滚轮和触控板。捕获本地快捷键与向目标应用注入按键分别管理，避免两套修饰键状态互相影响。

**Linux**　`LinuxInputDevices` 在进程内共享键鼠，通过 uinput 注入。鼠标按下时记录使用的相对或绝对设备，切换移动方式后仍用原设备抬键。联合清理期间持续持锁，避免旧的抬键越过新的按下。显示几何依赖 X11/XRandR，Gamescope 有单屏映射路径。缺少显示环境与缺少 uinput 权限需要分开诊断。通用触摸和笔入口目前为空操作。

## 5. 文本、手柄、触摸和显示

### 文本输入

物理按键用于快捷键、游戏和按下持续时间等场景，`performTextInput` 用于提交已完成编辑的文本。同一次输入只能选择一条提交路径，否则目标应用可能收到两份字符。

应用可以在点击时附带 `editFocusRequestId`，再用 `onTextInputDecision` 中的请求号关联焦点判断，避免用先前点击的异步结果打开输入框。事件还可携带 `secure`。记录诊断时应避免写入文本内容。Linux IBus 的准备与提交通过 token 配对，未完成的准备操作有超时恢复路径。

### 虚拟设备

- **手柄**　创建返回负 ID 时 Dart 返回 `null`。需要震动的调用方显式订阅。Windows 和 macOS 的回传同时匹配设备 ID 与实例 token，防止旧设备的迟到事件进入复用同一 ID 的新手柄。并发 `dispose()` 共享一次移除操作，失败后可重试。
- **macOS 原生触摸**　使用会话 owner 和真实 `CGDirectDisplayID` 准备设备。要求 macOS 27+、辅助功能权限及相应 HID 授权。准备失败时应用回退到鼠标。成功后按触点 ID 发送归一化坐标及 down、move、up。重置释放触点，传入 `dispose: true` 同时销毁设备。

### 显示与反馈

光标图像、位置和显示数量的订阅使用 `callbackID` 配对注册和注销。各平台实际产生的事件不同，例如 Linux 接受这些订阅调用但不发送对应反馈。应用应保留无反馈时的显示策略。

macOS Direct 由独立 helper 持有虚拟显示器。首次拿到显示 ID 只说明对象已分配，必须等目标模式核验成功才能使用请求的像素尺寸。详见[虚拟屏模式契约](macos-virtual-display-mode-contract.md)。Windows 无头显示器的控制台会话处理见[显示器保活设计](ensure-console-session-kickoff.md)。

## 6. 会话结束与异常恢复

Flutter 引擎、远控连接和系统设备的生命周期不同。一个引擎可以先后服务多个连接，多个插件实例也可能共享同一套键鼠。建议应用按以下顺序处理断线、退出和控制权切换。

1. **停止接收旧连接的输入。** 先关闭旧事件来源，避免清理完成后又收到迟到的按下事件。
2. **控制端归还本机输入。** 停止快捷键、文本和滚动捕获，解锁指针，按原 ID 注销监听。
3. **被控端释放持有状态。** 由管理共享输入的上层协调调用 `clearAllPressedEvents()`。该方法没有 peer 参数，多连接时不能让任意连接退出都清空其他控制者的持键。
4. **回收独立设备。** 按 owner 重置触摸，释放会话创建的手柄，撤销对应的显示配置。完成旧控制者的清理后再接收新控制者的输入。

引擎解绑负责撤销本实例的回调和原生资源。Windows 的末实例清理和 Linux 的进程级设备寿命都不能替代上述会话清理。

## 7. 如何验证设计约束

在插件根目录运行 `flutter test` 检查 Dart 接口和通道行为。原生测试与目标机验证各自覆盖不同风险。

| 场景 | 自动化入口 | 目标机观察 |
| --- | --- | --- |
| 通道兼容与回调 | `test/channel_contract_test.dart`、`test/hardware_simulator_method_channel_test.dart` | 旧端缺少可选方法时只执行一次回退 |
| Windows 后端与退出 | `windows/test/runtime_contract_test.cpp`、`windows/test/desktop_service_input_client_test.cpp` | 服务可用和中断时分别点击一次，确认无双击。按住多键断线后确认无持续重复 |
| Linux 捕获与设备切换 | `linux/test/linux_pointer_capture_test.cc`、`linux/test/linux_input_state_test.cc` | 快速重锁后无旧位移，跨相对和绝对模式拖动后能松键 |
| 设备所有权 | `test/gamepad_rumble_test.dart`、`test/macos/native_touch_harness.swift` | 重建设备后旧震动不串入新会话，触摸退出后无残留触点 |
| 移动端与浏览器 | `test/ios/mouse_input_harness.swift`、`test/web_capture_test.dart` | Android 重建 Activity、iOS 断开鼠标、浏览器退出锁定后检查本机操作和重复回调 |

上述场景是验证方法。真实输入送达、系统授权和设备兼容性需要在相应系统上确认。
