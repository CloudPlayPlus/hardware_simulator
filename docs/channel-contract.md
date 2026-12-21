# hardware_simulator 通道与平台能力

通道名为 `hardware_simulator`。M、W、L、A、I 分别表示 macOS、Windows、Linux、Android、iOS 中存在处理入口。平台列包含兼容空操作，实际能力还受权限、系统版本和构建条件约束。Web 直接使用浏览器 API，见末节。

下表按功能列出方法，返回列为 Dart 通道封装的结果。参数默认是 Map，空白表示无参数，? 表示可选。坐标、增量、压力和角度为 double，ID、按键、索引和模式为 int，开关为 bool，文本、owner、phase、action 为 String。void 表示忽略载荷，入队或返回成功不保证操作系统已消费。

## 捕获与光标

| 名称 | 平台 | 参数字段 | 返回 |
|---|---|---|---|
| `isLinuxPointerCaptureSupported` | L | | 原生 bool |
| `isMouseConnected` | AI |  | bool? |
| `lockCursor` | MWLAI | 仅 L 传 generation、relativeSender? | void |
| `unlockCursor` | MWLAI | 仅 L 传 generation | void |
| `unlockCursorAndReseed` | MWL | x, y, L 另传 generation | void |
| `hookCursorImage` | MWL | callbackID, hookAll | void |
| `unhookCursorImage` | MWL | callbackID | void |
| `hookCursorPosition` | MWL | callbackID | void |
| `unhookCursorPosition` | MWL | callbackID | void |
| `addDisplayCountChangedCallback` | WL | callbackID | void |
| `removeDisplayCountChangedCallback` | WL | callbackID | void |
| `startTrackpadScrollCapture` | M |  | bool |
| `startTextInputDecisionCapture` | MWL |  | bool |
| `startWindowsTextInputDecisionCapture` | W |  | bool |
| `stopTrackpadScrollCapture` | M |  | void |
| `stopTextInputDecisionCapture` | MWL |  | void |
| `stopWindowsTextInputDecisionCapture` | W |  | void |
| `startMacOSGlobeKeyProbe` | M |  | bool |
| `stopMacOSGlobeKeyProbe` | M |  | bool |
| `selectNextMacOSInputSource` | M |  | bool |
| `setMacOSSystemShortcutCapture` | M | owner, enabled | bool |
| `acknowledgeMacOSSystemShortcutCapture` | M | owner, challenge | void |
| `putImmersiveModeEnabled` | WL | enabled | bool |

## 注入、文本与设备

| 名称 | 平台 | 参数字段 | 返回 |
|---|---|---|---|
| `KeyPress` | MWL | code, isDown | void |
| `clearAllPressedEvents` | MWL |  | void |
| `mouseMoveR` | MWL | x, y, screenId | void |
| `mouseMoveA` | MWL | x, y, screenId, traceMapping? | void |
| `mouseMoveToWindowPosition` | MWL | x, y | void |
| `mousePress` | MWL | buttonId, isDown, editFocusRequestId? | void |
| `mouseScroll` | MWL | dx, dy | void |
| `trackpadScroll` | MW | dx, dy, phase, isMomentum | void |
| `performTextInput` | MWL | text | void |
| `getLinuxTextInputSetup` | L |  | Map |
| `setLinuxTextInputSetup` | L | expected, value | bool |
| `isLinuxEditFocusAvailable` | L |  | bool |
| `isLinuxTextInputAvailable` | L |  | bool |
| `prepareLinuxTextInput` | L |  | int |
| `finishLinuxTextInput` | L | token, backspaces, text | void |
| `prepareMacOSNativeTouch` | M | owner, screenId | bool |
| `sendMacOSNativeTouch` | M | owner, screenId, touchId, x, y, phase | bool |
| `resetMacOSNativeTouch` | M | owner, dispose | void |
| `touchEvent` | WL | x, y, touchId, screenId, isDown, editFocusRequestId? | void |
| `touchMove` | WL | x, y, touchId, screenId | void |
| `penEvent` | WL | x, y, screenId, hasButton, pressure, rotation, tilt, isDown, editFocusRequestId? | void |
| `penMove` | WL | x, y, screenId, hasButton, pressure, rotation, tilt | void |
| `penHover` | WL | x, y, screenId | void |
| `createGameController` | MWL |  | int |
| `doControlAction` | MWL | id, action | void |
| `removeGameController` | MWL | id | 1 转 void |
| `subscribeGamepadRumble` | MW | id, token | void |

## 显示管理

| 名称 | 平台 | 参数字段 | 返回 |
|---|---|---|---|
| `checkVddStatus` | W | | 原生 bool |
| `getMonitorCount` | MWL |  | int? |
| `ensureConsoleForDisplay` | W |  | bool |
| `recoverFailedParsecVdd` | W |  | bool |
| `initParsecVdd` | MW |  | bool |
| `createDisplay` | MW | exclusive?, retainModes?, configs? (List) | int |
| `finishWindowsExclusive` | W | displayUid | bool |
| `removeDisplay` | MW | displayUid | bool |
| `verifyExclusiveTarget` | W | displayUid | bool |
| `setPrimaryDisplayOnly` | MW | displayUid | bool |
| `getAllDisplays` | MW |  | int |
| `getCurrentMultiDisplayMode` | MW |  | int |
| `getDisplayList` | MW |  | List&lt;DisplayData&gt; |
| `changeDisplaySettings` | MW | displayUid, width, height, refreshRate, bitDepth? | bool |
| `getDisplayConfigs` | MW | displayUid | List&lt;Map&gt; |
| `getCustomDisplayConfigs` | MW |  | List&lt;Map&gt; |
| `setCustomDisplayConfigs` | MW | configs (List) | bool |
| `setDisplayOrientation` | MW | displayUid, orientation | bool |
| `getDisplayOrientation` | MW | displayUid | int |
| `setMultiDisplayMode` | MW | mode, primaryDisplayId | bool |
| `setPrimaryDisplay` | MWL | displayIndex | bool |
| `restoreDisplayConfiguration` | MW |  | bool |
| `hasPendingConfiguration` | MW |  | bool |
| `retainDisplayForHandoff` | W | 原始交接 Map | bool |
| `recoverDisplayHandoff` | W |  | Map? |
| `getLastDisplayError` | M |  | String? |
| `updateStaticMonitors` | MW |  | void |

## 系统与权限

| 名称 | 平台 | 参数字段 | 返回 |
|---|---|---|---|
| `getPlatformVersion` | MWLAI |  | String? |
| `checkMacOSPermissions` | M |  | Map&lt;String, bool&gt; |
| `requestMacOSPermission` | M | type | bool |
| `openMacOSPrivacySettings` | M | section | void |
| `registerService` | W |  | bool |
| `isRunningAsSystem` | WL |  | bool |
| `unregisterService` | W |  | void |
| `setDesktopServiceAvailable` | W | available | void |
| `showNotification` | W | content | void |
| `setDragWindowContents` | W | enabled | void |
| `beginActivity` | M | 直接传 String? | 原生 String |
| `endActivity` | M | 直接传 String | 原生 bool |
| `addCursorMoved` | I |  | 原生空操作 |
| `addCursorButton` | I |  | 原生空操作 |
| `addCursorScroll` | I |  | 原生空操作 |

## 原生回调

移动、滚轮、鼠标按钮、键盘、拦截键按注册顺序投递。回调中移除监听从下一次事件生效。光标与显示订阅按 callbackID 独立查找，注销后的晚到消息忽略。兼容表示仅保留旧事件的接收路径。

| 名称 | 平台 | 参数字段 | 返回 |
|---|---|---|---|
| `onLinuxPointerCapture` | L | generation, locked | 状态流 |
| `onLinuxPointerMotion` | L | generation, dx, dy | 已确认的当前代移动 |
| `onIPhoneMouseChanged` | I | available, assistive | 鼠标状态流 |
| `onIPhoneMousePosition` | I | x, y | 逻辑点 Offset |
| `onMacOSSystemShortcut` | M | 事件 Map，心跳包含 owner、kind、challenge | 快捷键流 |
| `onGamepadRumble` | MW | id, token, low, high | 按设备和令牌过滤 |
| `onCursorMoved` | MWAI | dx, dy | 移动或滚轮 |
| `onCursorScroll` | AI | dx, dy | 移动或滚轮 |
| `onCursorButton` | AI | buttonId, isDown | 鼠标或键盘 |
| `onKeyboardButton` | A | buttonId, isDown | 鼠标或键盘 |
| `onKeyBlocked` | W | keyCode, isDown | 按键拦截 |
| `onTrackpadScroll` | M | x, y, dx, dy, phase, isMomentum | TrackpadScrollEvent |
| `onMacOSGlobeKeyProbe` | M | Map | 无参通知 |
| `onMacOSGlobeKeyProbeStatus` | M | armed | bool |
| `onTextInputDecision` | MWL | active, secure?, editFocusRequestId? | TextInputDecision |
| `onWindowsTextInputDecision` | 兼容 | active, secure?, editFocusRequestId? | TextInputDecision |
| `onCursorImageMessage` | MW | callbackID, message, msg_info, cursorImage (Uint8List) | 图像 |
| `onCursorPositionMessage` | MW | callbackID, message, screenId, xPercent, yPercent | 位置 |
| `onDisplayCountChanged` | W | callbackID, displayCount | 屏幕数 |

## 错误与不支持行为

- 通道原生错误透传 PlatformException，部分非法参数返回 BAD_ARGS。M 未识别方法返回 nil，其余原生端未实现通常触发 MissingPluginException。不能把 nil 当作能力声明。M 的虚拟屏受发行条件限制，原生触摸要求 macOS 27 及可用设备。
- W 手柄订阅失败返回 rumble_unavailable，文本校验失败返回 INVALID_TEXT。L 显示、设备、捕获、文本不可用分别可能返回 DISPLAY_UNAVAILABLE、UINPUT_UNAVAILABLE、POINTER_CAPTURE_FAILED、TEXT_INPUT_UNAVAILABLE，不支持的操作可返回 UNSUPPORTED。
- L 的 mouseMoveToWindowPosition、通用触摸、笔、光标订阅和显示数量订阅为空操作，设置主屏返回 false。非 L 传非零 relativeSender 抛 UnsupportedError。L 订阅震动直接返回。手柄移除结果非 1 抛 gamepad_remove_failed。
- 缺失触控板注入方法时回退一次 mouseScroll。触控板或文本捕获不可用时启动返回 false、停止静默，文本先尝试旧 Windows 名称。Globe 启动和切换输入源缺失返回 false，停止缺失返回 true。
- 非 W 服务注册返回 false，isRunningAsSystem 返回 true，服务状态通知、注销、系统通知和更新静态屏幕直接返回。A/I 显示数固定为 1，创建手柄返回 -1，桌面光标及显示监听注册被跳过。A/I 只负责控制端捕获。
- Web 返回 userAgent 和单屏，使用 Pointer Lock、DOM 鼠标移动、按键与滚轮，左中右及侧键按 1–5 编号。其余沿用平台接口默认值，包括空事件流、权限空表、可选探测 false、Linux 文本准备 0。无注入、虚拟手柄和显示管理实现的方法通常抛 UnimplementedError。浏览器不经原生通道。
