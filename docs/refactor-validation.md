# hardware_simulator 跨平台复验记录

2026-12-21，macOS arm64，Flutter 3.41.6。插件基线 f9c3d2d，集成代码 6b6f855。客户端以 3af95eae 为基线，测试提交 edf8d9a0。Book 的输入生命周期合同位于 e707e40。均为本地开发结果，尚未发布。

## 目录与构建

| 阶段 | 归档与保留项 | 验证证据 |
|---|---|---|
| [M5](macos-refactor-m1-m5.md) | 3e1745b。25 个 Swift 文件归入 Bridge、Capture、Cursor、Display、Gamepad、Input、System、Touch。Classes 仅保留注册入口。podspec 已递归匹配，更新 CI 和独立脚本路径 | 两套全新 DerivedData 的 RunnerTests 通过非 DMG 60 项、DMG 61 项。8 个独立 harness 通过。异常退出恢复用模拟 HID 配置。主应用 Local Debug 两种条件均构建成功，未签名打包 |
| [W5](windows-refactor-w0-w5.md) | 1fb3dac。bridge、input、capture、cursor、display、gamepad、service。保留插件和 C API 入口、共享日志头、include、test。两份 CMake 同步，移除缺少源码的旧示例目标。历史 cursor_monitor_sample.cc 不参与插件构建 | 便携 CTest 2/2。Zig 0.14.1 针对服务及 Direct Input 各交叉编译 23 个生产源文件。按各测试配置编译 16 个测试文件，链接 input_builder_test.exe。未执行 Windows 程序 |
| [L5](linux-refactor-l0-l5.md) | 522229b。bridge、input、capture、display、gamepad。无独立光标后端。保留 GObject 注册、私有入口头、include、test、udev。CMake 已更新插件与原生测试路径 | 两组 ARM64 Linux 编译，每组 15 个生产、10 个测试源文件，分别开启和关闭 IBus 与 AT-SPI。含 Wayland 协议对象的可重定位链接通过。ASan/UBSan 下通过 Gamescope、鼠标状态、联合清理，用 libevdev 替身隔离设备 |
| [A3 / I3](mobile-refactor-a0-i3.md) | Android 使用 LockedKeyboard、PointerCapture。iOS 使用 IOSMouseMonitor、IOSImmersiveMode | Android 35 android.jar、Kotlin 1.8.22、JDK 17 直接编译，JUnit 10/10。主应用 APK 缺 Android SDK。iOS 鼠标 harness、设备与模拟器 arm64 插件链接、未签名 iOS Debug Runner 构建通过 |

## 公共接口与主仓

- C0 见[通道与平台能力](channel-contract.md)。C1 通过 Dart part 保持原库中的公开类型和入口。事件分发独立，统一设备坐标、订阅参数与显示列表转换。监听自注销、整数坐标转换及非法事件过滤由契约测试覆盖。
- C2 在插件根目录运行 `dart analyze lib test` 无诊断，`flutter analyze --no-pub --no-fatal-infos` 有 262 条示例 info，无警告和错误。`flutter test --no-pub` 通过 40 项，跳过 1 项 Windows 测试。`flutter test --platform chrome test/web_capture_test.dart` 通过 1 项。示例和客户端 Web Release 构建通过。客户端 Wasm 预检仍报告第三方依赖不兼容，仅确认 JS 产物。
- 隔离客户端运行权限、Skydive input 及 rd_linux_text_input_test 共通过 127 项，跳过 1 项 Windows 交互测试。新增两例使用独立会话和共享持有者，记录首按、撤权或关闭、另一端拖动以及末次释放。
- 原有未提交实现按平台整体保存，历史行为修正与迁移已混在同一批源码中。后续文件移动与构建修正分别提交。插件 CI 增补 Linux 隔离测试、Windows 示例和 iOS 鼠标检查，仅在本地校验工作流语法，尚无远端运行结果。

## 待验收与合入条件

1. M5 在授权测试机验证登录窗口、真实远控与 Skydive 交替输入、异常退出后实际映射恢复和发行权限。未让当前用户注销或修改真实 HID。
2. W5 按专项记录在 MSVC 运行全量 CTest，确认包含 direct_input_client。服务与 Direct Input 宿主分别验证切换、双引擎两种退出顺序、晚到回调、拖动、多屏 DPI、独占恢复与震动注销。
3. L5 在 Linux 完成最终链接、CTest、隔离 D-Bus 和 Xvfb 测试，实测 uinput 权限、X11 多屏、Wayland、Gamescope、IBus 及退出。
4. A3 在安装项目所需 SDK 的环境构建 APK。Android 手机、TV、iPhone、iPad 按移动端记录验证锁定、切后台、重建、热插拔、重连及 UI 恢复。
5. 桌面三端使用相同硬件及负载对照基线，记录连续移动与按键 P50/P95、CPU、线程数和退出残留。已有 macOS 插件内部计时不能代表真实宿主延迟。
6. 先合插件，再更新客户端子模块到已合并提交，复跑宿主与真实远控链路。当前仅本地验证工作树检出候选插件，客户端提交中未引用未发布的对象。异常时按功能回退，涉及外部状态先走对应恢复流程。
