# 移动端输入重构 A0–A3 / I0–I3

> 本文按阶段记录当时的实现与验证。目录迁移、最终集成结果和未验收项目见[跨平台复验记录](refactor-validation.md)。

以下基线来自 8b829bd 和客户端 MainActivity 的源码。保留 hardware_simulator 通道、Dart API、参数和返回值。两端仅捕获控制端输入。

## Android

- A0　MainActivity 依次调用快捷键、本地媒体音量、普通按键处理器、HardwareSimulatorActivityBridge 和系统默认处理。任一处理器消费后即返回。解锁时插件不拦截，锁定时键盘按下发送 true，其余动作发送 false。普通键透传 keyCode。
- A1　PointerCapture 在 API 26 起绑定内容视图，窗口重新获得焦点时重新请求捕获。API 30 起启用 TRACKBALL 无缓冲分发。移动沿用 CapturedMouseMotion 的历史样本累加，滚轮按 H/V 输出 dx/dy。左、中、右分别为 1、2、3，鼠标 Back 为 3，其他按钮保留原值。停止时移除监听、释放指针并还原焦点属性。
- A2　LockedKeyboard 在 TV 上将菜单映射为 1082，音量加减为 1024/1025，上下左右为 1019–1022，非零扫描码的中心键为 1023。手机中心键和 TV 零扫描码中心键只消费。非键盘来源仅 TV Back 被消费。配置变更保留锁定请求并解绑旧视图与桥接器，普通解绑、引擎退出或显式解锁清除请求。
- A3 待真机　手机和 TV 上依次锁定两次、移动和滚动、按键、切后台再返回、旋转或重建 Activity、解锁两次。核对每个事件只转发一次，旧视图无回调，解锁后系统方向键和返回键正常。再验证配置变更间隙解锁以及锁定过程中销毁引擎。

## iOS

- I0　iOS 14 以下沿用空操作。iPhone 锁定时监听 GCMouse 和悬停位置，发布逻辑点坐标及辅助触控状态。iPad 和 Mac 上的 iOS 应用全程监听，锁定时请求系统指针锁定并过滤间接指针触摸。相对移动均反转 Y。iPhone 忽略零移动，滚轮输出 (x, -y)，支持前三键及两个侧键。iPad 仅前三键，滚轮 Y 轴输出 (-y, 0)，X 轴输出 (0, -x)。
- I1　IOSMouseMonitor 管理通知、手势和输入回调。两端复用 IOSMouseCapture，多个设备共按时只在最后一个释放或断开后发送抬起。iPad 原先逐设备直发，现也会合并同键并在断开时补发抬起。iPhone 解锁仍由 Viewer 统一释放。解绑按实际注册记录清理，失效绑定不再转发输入。
- I2　IOSImmersiveMode 将状态保存在控制器上，解锁和引擎退出时清除指针锁定与边缘手势延迟。沿用原有 Home Indicator 偏好，锁定为 false，解锁为 true。
- I3 待真机　iPhone 切换辅助触控并验证悬停位置、热插拔和侧键。iPad 验证锁定前后移动、滚轮方向与触摸过滤。两端按住断开、重连、双鼠标按同一键、反复进出远控和销毁引擎，检查无残留按键、重复通知或系统手势异常。

## 本地验证

- Android 35 android.jar、Flutter 3.41.6 flutter.jar、JDK 17 和 Kotlin 1.8.22 直接编译插件与测试，JUnit 5 运行 10 项全部通过。未执行 Gradle 宿主构建。
- Swift 鼠标 harness 通过，覆盖多设备、重连、释放和滚轮映射。使用 iPhoneOS 和 iPhoneSimulator SDK 分别编译链接 arm64 插件动态库通过。
- flutter test --no-pub 通过 31 项，跳过 1 项 Windows 专用测试。flutter analyze --no-pub 报告 2 条示例警告和 271 条提示，均在未改动的 Dart 文件中。
- 主应用依赖客户端子模块，当前未切换到本工作树。两端主应用集成构建和外设验收仍待完成。
