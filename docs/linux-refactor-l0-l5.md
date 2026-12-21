# Linux 输入重构 L0–L5

> 本文按阶段记录当时的实现与验证。目录迁移、最终集成结果和未验收项目见[跨平台复验记录](refactor-validation.md)。

## L0 基线

独立工作树分支为 `refactor/hardware-simulator`，基线为 `8b829bd`。与主仓引用的 `c15682e1` 比较，原有 linux 和 lib 目录内容相同。初始化的 inputtino 为 `b887f6a`。改动前 Gamescope 坐标测试可在本机运行，原插件入口可交叉编译。当前环境是 macOS arm64，没有 /dev/uinput、DISPLAY、WAYLAND_DISPLAY 或 Linux 桌面，无法测量 Linux 权限或输入送达。

## L1–L4 实现

- LinuxInputDevices 按进程共享，键盘初始化、能力探测、按键和清理使用同一把锁。沿用 LinuxKeyboard 的 VK 映射、EV_REP、重复包去重和同步失败补发。
- 鼠标仍延迟创建。LinuxMouseState 记录按下时的设备模式，跨模式释放使用对应设备和最近绝对落点。联合清理持续持锁，避免旧 up 越过新 down。两种设备均尝试清理，保留鼠标错误优先。inputtino 按钮接口返回 void，不能据此确认内核已收到事件。
- linux_display 负责 X11、XRandR 和根桌面坐标。Gamescope 保留单屏路径，不先创建虚拟鼠标。捕获继续按 generation 解锁和重定位。
- LinuxSession 按注册实例持有捕获、沉浸输入、编辑焦点、手柄和 Gamescope 对象。解绑先撤销回调，再销毁资源。旧 IBus 请求不会继续提交文本或向原通道回复，已准备但未完成的事务仍通过现有 1500 ms 超时恢复。进程共享键鼠保留到进程退出，会话结束仍需上游调用 clearAllPressedEvents。
- 保留全部 39 个通道方法。非 map 参数、超出 int 范围的整数及不能安全转换的相对坐标返回 BAD_ARGS。示例的 Linux 注册文件随当前 pubspec 刷新，移除已停用的 pointer_lock。

## L5 本次证据

- Flutter 3.41.6 的 flutter test --no-pub 通过 31 项，跳过 1 项 Windows 专用测试。
- macOS Clang 在 ASan 和 UBSan 下运行 linux_input_state_test 和 linux_gamescope_pointer_mapping_test。多屏负原点、边界、拖动跨设备释放、重复清理及滚动转换通过。另用临时 libevdev 替身运行 linux_input_test，实际编译 inputtino 鼠标和插件键鼠实现，覆盖权限失败与重试、重复键、双键双按钮联合释放。没有向桌面注入事件。
- Zig 0.14.1 使用 Debian 12 arm64 头文件、Wayland 生成协议和 Flutter Linux 头文件，分别在同时开启和同时关闭 IBus、AT-SPI 时交叉编译 15 个生产和 10 个测试 C++ 文件。两组生产对象及协议 C 对象完成可重定位链接。示例 main、my_application 和生成的注册代码也与插件对象完成可重定位链接。尚未完成依赖库的最终链接或运行 Linux 测试程序。
- Flutter 在 macOS 拒绝执行 flutter build linux。Linux 宿主和真实桌面验收仍待执行，主仓子模块指针未改动。

## Linux 复验

从本工作树的 example 目录执行，确认生成的插件符号链接指向本工作树。下面按 x64 Debug 举例，ARM64 改用对应目录。

~~~sh
flutter pub get
flutter build linux --debug
build=build/linux/x64/debug
p="$build/plugins/hardware_simulator"
cmake -S linux -B "$build" -DHARDWARE_SIMULATOR_INPUT_TESTS=ON -DHARDWARE_SIMULATOR_POINTER_TESTS=ON
cmake --build "$build" --target hardware_simulator_test linux_input_test linux_input_state_test linux_gamescope_pointer_mapping_test linux_text_input_test linux_text_input_setup_test linux_pointer_capture_test linux_immersive_input_test
ctest --test-dir "$p" --output-on-failure
"$p/linux_text_input_test"
"$p/linux_text_input_setup_test"
GDK_BACKEND=x11 xvfb-run -a "$p/linux_pointer_capture_test"
GDK_BACKEND=x11 xvfb-run -a "$p/linux_immersive_input_test"
~~~

输入法设置测试需要 GNOME settings schema。安装 IBus 和 AT-SPI 开发包后还需执行隔离测试。

~~~sh
cmake --build "$build" --target linux_edit_focus_test linux_text_input_ibus_test
python3 ../linux/test/run_isolated_dbus_test.py -- "$p/linux_edit_focus_test"
bash ../linux/test/run_ibus_test.sh "$p/linux_text_input_ibus_test"
~~~

在接入该版本的 CloudPlayPlus Linux 宿主上验证无权限后重试、真实按住重复、双键拖动后连续清理、X11 多屏落点、Gamescope 焦点、Wayland 锁定与解锁重定位、IBus Unicode 编辑及恢复。双实例按两种顺序退出，确认存活方仍可投递，异步晚到不向已解绑的引擎发送消息。指针自动化只在隔离 Xvfb 或嵌套 Weston 中运行。
