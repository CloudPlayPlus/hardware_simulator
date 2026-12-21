# Windows 输入重构 W0–W5

> 本文按阶段记录当时的实现与验证。目录迁移、最终集成结果和未验收项目见[跨平台复验记录](refactor-validation.md)。

独立工作树基线为 8b829bd。与专项计划的 c15682e1 相比，windows 和 lib 没有差异。保留 C API 注册入口、hardware_simulator 通道和原有全部方法名。未修改 Dart、服务 IPC、驱动或主仓子模块指针。

## W0 基线和风险

- 服务版按连接和入队结果返回。Direct Input 构建中，SYSTEM 进程创建直接后端，启动成功后入队。两条路径返回 true 时不再本地投递，queued 只表示接受请求。
- 未连接、入队拒绝或直接后端启动失败时走本地 SendInput。第一次失败后在新线程再试一次，之后按原有桌面句柄比较决定是否重复。调用方同步等待。带 CPPR 标记的窗口光标复位只发一次本地输入。
- 原代码遍历 unordered_map 期间，释放函数擦除当前元素。用两键最小模型在 macOS 的 AddressSanitizer 下复现迭代器递增时的 heap-use-after-free。旧版的进程运行标志和实例线程句柄分属不同对象，A 启动、B 先退出可能导致 A 留下可连接线程。这个退出风险来自代码审计，尚未用旧 Windows 宿主复现。

## 模块与行为

| 阶段 | 代码与约束 |
|---|---|
| W1 | input/keyboard_injector.h 构造 VK、扫描码、扩展键和抬键字段。input/input_dispatcher.cpp 统一处理路由和诊断。 |
| W2 | input/mouse_injector.cpp 处理鼠标、滚动、屏幕快照和窗口映射。显示变化时一次发布完整快照，读者获取副本。 |
| W3 | WinInputRuntime 以同一事件锁串行处理状态更新、重复和释放。RepeatMonitor 每约 50 ms 检查一次，末键 500 ms 后重复，触点间隔 300 ms，笔间隔 50 ms，纯悬停空闲 250 ms 退出。清理遍历副本。触点按有效数量查找，允许 ID 0，抬起后移除，其他在场触点以 UPDATE 上报。屏幕消失时用上次位置抬起。 |
| W4 | RuntimeLease 协调首次创建与末次退出。最后一个实例退出时在生命周期锁外停止并等待监控，恢复显示，关闭输入服务，最后销毁指针设备。普通 peer 断开继续由上层管理。Close 会丢弃待发服务队列，退出不能用作送达确认。 |
| W5 | bridge 按输入、订阅、手柄、显示和系统方法分派。窗口、delegate 和订阅令牌按注册实例管理。控制台和 Parsec 工作使用 Windows 线程池，分别调用 WTS 路径和独立服务命令，不使用共享输入客户端。消息窗口按进程唯一请求号在平台线程取走一次回复，解绑清空。showNotification 补全成功回复。 |

## 验证范围

本机为 macOS。Flutter 测试通过 31 项，跳过仅 Windows 运行的服务卸载测试。可移植 CTest 通过 runtime_contract 和 rumble_callback_registry_test。运行时测试另通过 ASan 和 UBSan。使用 Zig 0.14.1、Flutter Windows 头文件和主仓已有服务头文件，分别定义 CLOUDPLAYPLUS_SERVICE_CONSOLE_RECOVERY 和 CLOUDPLAYPLUS_DIRECT_INPUT，交叉编译插件入口、桥接、输入、光标、手柄和服务客户端。input_builder_test 已链接为 x64 Windows 可执行文件。以上没有运行 Windows 程序。

在 Windows 的独立插件工作树运行以下命令。独立工作树需显式指定旁边主仓的服务源码，确认 ctest 列表包含 direct_input_client。示例工程另有 Flutter 插件级测试，覆盖同 ID 的两个引擎、异步回复和解绑。

~~~powershell
cmake -S windows/test -B build/native-tests -A x64 "-DCLOUDPLAYPLUS_SERVICE_SOURCE=$((Resolve-Path ../cloudplayplus/windows/desktop_service).Path)"
cmake --build build/native-tests --config Debug
ctest --test-dir build/native-tests -C Debug --output-on-failure
flutter test
cd example
flutter build windows --debug
~~~

待 Windows 验收的项目包括主仓分别接入本工作树版本后的服务版与 Direct Input 全量构建、双引擎两种退出顺序和重注册、控制台和 Parsec 晚到结果、服务切换、登录桌面、多屏跨 DPI 拖动、悬停与触笔重建、独占屏恢复、震动注销及退出线程数。沿用宿主在平台线程串行处理窗口事件与虚拟显示的前提。没有验证多个独立平台线程并行访问同一套 Win32 钩子。
