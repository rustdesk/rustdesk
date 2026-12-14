# FamilyLink 源码架构审计

**结论：先复用 Android 被控链路，先解决“谁能请求、谁在操作、怎样立即停止”。** 本仓库已经有 Android 录屏、手势和文本输入实现，不需要另造远控引擎。iPhone 可作为控制端开发，不是本项目现有的被控端。现有的通用远控授权不能直接当成家庭授权。

## 1. 证据边界

- 本地 `master`：`db75331268219adedc271704aab150f109ed751c`；`.gitmodules` 中的 `libs/hbb_common` 已检出 `4aa4ed26519b15ede45ca3fa5b955c687b4cd3ae`。行号相对此快照，合并上游后按符号复查。
- 方法：沿构建条件、协议字段、调用点和回调做静态追踪，重点是移动端和远控相关共享代码，不是逐行审计所有桌面后端、第三方库或密码学证明。下文“已有”表示有实现；未编译、部署、抓包或用小米/Redmi、iPhone 实测。性能、机型兼容和商店准入均非已验证结果。
- 本树**没有** hbbs/hbbr 的服务端工程、FamilyLink 业务服务或其 Compose 编排。另只读核对了外部 [rustdesk-server 1.1.16](https://github.com/rustdesk/rustdesk-server/tree/73523b31cfd25d77dee862e6fc9f5e1fb5e485ef) 的关键函数，不能据此推定任何已部署版本或协议兼容性。根 `Dockerfile` 装有编译器、GTK 等构建依赖，不是家庭后端部署清单。
- 本地没有 `flutter/lib/generated_bridge.dart`、`src/bridge_generated.rs`、`src/bridge_generated.io.rs`、`flutter/web/js/`。按 `AGENTS.md:76-105`，前三者是 CI 生成物，最后一个是独立 Web 运行时；未生成、未补造。`flutter/lib/web/bridge.dart:168,1472` 有 Web 包装，`cmLoginRes` 为未实现分支，不是 Android 服务实现。

## 2. 依赖与职责

| 层 | 已核对的文件和符号 | 对产品的含义 |
|---|---|---|
| 构建 | `Cargo.toml:1-78,217-223`、`Cargo.lock:2818`、`flutter/pubspec.yaml:1-53` | Rust `rustdesk` 1.5.5，Flutter `flutter_hbb` 1.5.5+73；默认 feature 是 `use_dasp`，`flutter` 启用 FRB，锁定版本与 Dart 均为 1.80.1。`hwcodec`、`mediacodec` 不是同一开关。 |
| 移动构建 | `.github/workflows/flutter-build.yml:868-960,1523-1723`、`flutter/ndk_arm64.sh`、`flutter/android/app/build.gradle:68-104`、`flutter/ios/Podfile:4` | Android arm64 脚本用 `flutter,hwcodec`，CI 安放 `librustdesk.so`；iOS 构建静态库，Podfile 平台 15.0。Android 主配置 minSdk 22、compile/target 36；可安装不代表手势可用。 |
| 公共网络 | `libs/hbb_common/protos/rendezvous.proto`、`libs/hbb_common/src/config.rs`、`libs/hbb_common/src/stream.rs`、`libs/hbb_common/src/tcp.rs`、`libs/hbb_common/src/webrtc.rs` | 注册、打洞、中继信令、ID、密钥、传输封装。`Config::get_id/get_key_pair` 不是家庭账户目录。不要为家庭业务改子模块。 |
| 端到端协议 | `libs/base/protos/message.proto:25,68,147,190,197,298,333,633,712,1005`、`libs/base/build.rs`、`libs/base/src/lib.rs`、`libs/base/src/config/keys.rs` | `LoginRequest`、`Hash`、`VideoFrame`、输入及权限在 `base`，不是当前子模块的 rendezvous 协议。Rust 生成并重导出 `message_proto`；Android Gradle 也从此文件生成 Java lite。选项只从 `base::config::keys` 导入。 |
| 主控 | `src/client.rs`、`src/client/io_loop.rs`、`src/ui_session_interface.rs`、`src/flutter.rs`、`src/flutter_ffi.rs` | 选择连接、登录、处理视频和本地输入，驱动 Flutter 会话。 |
| 被控 | `src/server.rs:133,214,265,470,651`、`src/server/connection.rs`、`src/server/service.rs:9-23` | `Server` 管理本机连接和服务订阅，`Connection` 管单条连接。此处的 server 是父母手机上的被控引擎，不是云服务器。 |
| 系统适配 | `src/platform/mod.rs:26,113-148`、`src/platform/android_log.rs`、`libs/scrap/src/android/ffi.rs`、Kotlin | 包括 Android 日志、WakeLock、JNI。没有 `src/platform/android.rs` 单一总入口；Android 输入不依赖桌面 `enigo` 路径。 |

## 3. 从孩子的手机到父母的屏幕

### 3.1 发起和寻址

1. `flutter/lib/mobile/pages/connection_page.dart` 是连接 UI；`flutter/lib/models/model.dart:4172,4223` 调用 `bind.sessionAddSync`、`sessionStart`。`src/flutter_ffi.rs:152,195` 接入 `src/flutter.rs:1306,1395` 的 `session_add`、`session_start_`。`src/client/io_loop.rs:164-253` 的 `io_loop` 调用 `Client::start`。Dart 与 Rust 之间有会话事件流，不是原生平台各做一套网络栈。
2. 被控侧 `start_server` → `RendezvousMediator::start_all`（`src/rendezvous_mediator.rs:315-359`），启动网络探测、同步任务、服务及按配置工作的入口。`register_peer/register_pk`（1298、1345 附近）向 ID 服务注册；`handle_resp` 处理公钥确认、打洞和中继请求。`NOT_DEPLOYED` 是注册响应分支，不代表所有 OSS 部署都要求商业账号。
3. `src/client.rs:374,955-1053,1399,1790,1855`：`PunchHoleRequest`、`PunchHoleResponse/RelayResponse`、`connect`、`request_relay/create_relay`。被控侧对应 `handle_punch_hole`、`handle_request_relay`、`create_relay`。存在 TCP、UDP/KCP、IPv6、WebRTC 等受能力和配置影响的候选，部分并发竞速，不是固定串行。WebRTC 也可能经 TURN；不能只看协议名判定 P2P，更不能假设 OSS 版本支持每种协商。
4. 入站多条路径最终调用 `src/server.rs:214` 的 `create_tcp_connection`（名称含 TCP，参数为 `Stream`），先执行 `admit_unauthorized`、未授权包长限制和 `identity_handshake`，再 `Connection::start`。同时存在 `direct_server`（`src/rendezvous_mediator.rs:1411`，受配置限制）和 LAN 发现响应（`src/lan.rs:27-51`）。关闭发现不能替代入站验证。

### 3.2 服务端及配置：内外分清

外部版本由 `Cargo.toml` 的 `hbbs` 包及 `hbbr` 二进制定义。核对位置：

- [src/main.rs:28-35](https://github.com/rustdesk/rustdesk-server/blob/73523b31cfd25d77dee862e6fc9f5e1fb5e485ef/src/main.rs#L28) → [src/rendezvous_server.rs](https://github.com/rustdesk/rustdesk-server/blob/73523b31cfd25d77dee862e6fc9f5e1fb5e485ef/src/rendezvous_server.rs#L317)：`handle_udp` 处理 `RegisterPeer/RegisterPk`，该版不接受 UDP `PunchHoleRequest`；`handle_tcp` 处理打洞请求和 `RequestRelay`；`handle_online_request` 查询状态。`get_pk`（1196）有签名条件，使用服务端私钥签发 ID 与公钥关联。发现在线不等于本人同意。
- [src/hbbr.rs](https://github.com/rustdesk/rustdesk-server/blob/73523b31cfd25d77dee862e6fc9f5e1fb5e485ef/src/hbbr.rs) → [src/relay_server.rs:425-464](https://github.com/rustdesk/rustdesk-server/blob/73523b31cfd25d77dee862e6fc9f5e1fb5e485ef/src/relay_server.rs#L425)：`make_pair_` 读取 `RequestRelay`，配置了 key 时检查对应字段，按 UUID 配对，`relay` 转发。未见这里判断家庭关系、屏幕授权或输入范围。中继标识不是成员凭证。
- 本地 `flutter/lib/common.dart:3018-3021,3680-3683` 保存 `custom-rendezvous-server`、`relay-server`、`api-server`、`key`。`libs/hbb_common/src/config.rs:116-122,1071-1118` 有默认服务器和端口；`src/rendezvous_mediator.rs:1375` 依次考虑显式中继、信令返回、主机相邻端口。`src/common.rs:2167` 在 key 为空时可使用内置公钥。自建版需验证**实际生效值**，不能只看设置页。
- `src/hbbs_http.rs`、`src/hbbs_http/account.rs`、`src/hbbs_http/sync.rs:193-256,301-309` 是 HTTP 客户端。`src/common.rs:1279-1322` 可能从自定义 ID 地址派生 HTTP API 地址；`heartbeat_url` 可因配置禁用或过滤。**留空 API 不等于一定不发请求**。需核验心跳、系统信息、审计目的地，不把家庭服务伪装成上游 API。

### 3.3 握手、批准与订阅

- `src/client.rs:1655-1775` 以配置根验证 ID/公钥，再验证被控端 `SignedId`，协商 `PublicKey`；`src/server.rs:265-355` 对应签名与密钥设置。`libs/hbb_common/src/stream.rs:87,145`、`tcp.rs:375-410` 实现协商、状态和 secretbox；WebRTC 走 DTLS，可信身份路径校验指纹绑定。无可信身份等兼容分支可能返回未安全状态。`src/client/io_loop.rs:239-250` 对非直接 IP 的不安全连接走 `confirm_insecure_connection`，并非绝对拒绝。此握手不能证明操作者是某位子女。
- `src/client.rs:3782-3901,4655` 组装 `LoginRequest` 和处理 `Hash`。`my_id/my_name` 由发送方填写。`src/server/connection.rs:3033-3337` 检查登录范围并按配置进入点击、密码、近期会话、2FA 等路径；`libs/hbb_common/src/password_security.rs:43-84` 有不同验证模式。`Both` 不等于“密码加本人点击缺一不可”。
- `flutter/lib/models/server_model.dart:687` → `src/flutter_ffi.rs:2268` 的 `cm_login_res` → `src/ui_cm_interface.rs:367` 的 `authorize` → `ipc::Data::Authorize`（`src/server/connection.rs:813`）。`send_logon_response_and_keep_alive` 在 1947 开始、2003 写入 `authorized`，`try_sub_monitor_services` → `add_monitor_connection`。登录前 `LOGIN_GRACE` 为 180 秒，**不是**共享时长。`authorized_message_scope_violation` 等限制会话类型，`post_conn_audit` 有通用审计逻辑，不等于已有家庭同意记录。

## 4. Android 被控端独立核验

本节 Kotlin 文件均在 `flutter/android/app/src/main/kotlin/com/carriez/flutter_hbb/`，唯 `ffi.kt` 在 `flutter/android/app/src/main/kotlin/`。`AndroidManifest.xml`、`res/xml/accessibility_service_config.xml` 相对 `flutter/android/app/src/main/`。

### 4.1 哪个动作真正开始共享

1. `ServerModel.startService`（`flutter/lib/models/server_model.dart:442`）通过 `flutter/lib/models/native_model.dart:59` 的 `MethodChannel('mChannel')` 调用 `init_service`，还会 `bind.mainStartService`。`MainActivity.kt:293-317` 绑定 `MainService`；若尚未 ready，打开 `PermissionRequestTransparentActivity`。`MainService.onCreate`（239）已可 `FFI.init/startServer`，由 `src/flutter_ffi.rs:3080` 进入 Rust。**服务启动早于成功投屏是可能的**。
2. `PermissionRequestTransparentActivity.kt` 调用 `createScreenCaptureIntent`；API 34+ 使用 `createConfigForDefaultDisplay()`，请求默认显示屏，不是已支持单应用安全控制。成功且数据非空才将结果送入 `MainService`；拒绝走失败回调或返回值。普通取消经 `MainActivity.kt:244` → `flutter/lib/mobile/pages/server_page.dart:973` → `stopService`。
3. `MainService.kt:347-365,451-503,872-918`：`onStartCommand` → `replaceMediaProjection`，先增加投屏前台服务类型，再 `getMediaProjection`、注册 `onStop`、设 `isReady`。Manifest 声明 `specialUse|mediaProjection|microphone`；运行时组合类型。`isReady` 仅说明有投屏对象，不代表已发帧。
4. 两个入口需一起考虑：`ServerModel.sendLoginResponse` 允许后另调 `start_capture`，没有等待它成功才更新 UI；`src/flutter.rs:1539` 还会经 `rustSetByName("add_connection")` 到 `MainService.kt:115-140`，已授权、非文件且未采集时也会启动。只改 Flutter 弹窗覆盖不全。
5. `MainService.startCapture`（574）→ `createSurface`（391）→ `startRawVideoRecorder` → `createOrSetVirtualDisplay`（735）。`useVP9=false`，当前主路径是 `ImageReader`、RGBA_8888、`acquireLatestImage`、`FFI.onVideoFrameUpdate`，不是 Kotlin 直接向网络发 VP9。API 30+ 还尝试音频，`AudioRecordHandle.kt:57-99` 检查 `RECORD_AUDIO` 并区分回放和通话。只看版必须连采集副作用一起收窄。
6. `libs/scrap/src/android/ffi.rs:65-125` 将 DirectByteBuffer 数据复制入 Rust 最新帧缓冲；`libs/scrap/src/common/android.rs:38` 的 `Capturer::frame` 取出 `PixelBuffer`。`src/server/video_service.rs:822,1216,1334` 负责取帧、Android 缩放协调、`encode_to_message` 和 `send_video_frame`。编码选型见 `libs/scrap/src/common/codec.rs`，码率/帧率见 `src/server/video_qos.rs`。`src/client/io_loop.rs:1719,2926` → `src/client.rs:3996` 视频线程 → `src/flutter.rs:881,1210,1739` 移动 RGBA 软渲染交接。是否硬编、耗电、端到端延迟待测。

### 4.2 输入不是桌面模拟

- Manifest 48-61 声明 `InputService : AccessibilityService`，由 `BIND_ACCESSIBILITY_SERVICE` 保护，XML 声明手势与窗口内容能力。`ServerModel.toggleInput/showInputWarnAlert`（338、907）引导进入系统设置，`common.kt:startAction` 启动设置；仍需本机用户开启。`InputService.notifyInputState` → `Java_ffi_FFI_setInputServiceOpen`（`src/flutter_ffi.rs:3192`）及 Dart `changeStatue` 同步 `enable-keyboard`，它是可用性信号，不是某个家人的许可。
- `flutter/lib/models/input_model.dart:1419,1654` 和 `flutter/lib/mobile/pages/remote_page.dart:367,407`发鼠标、指针或文本；`src/flutter_ffi.rs:691,707,1960,1992`、`src/ui_session_interface.rs:914` 将字符串封为 `KeyEvent.seq`。被控端 `Connection::on_message` 在 `authorized` 后处理，Android 三条分支（3343、3387、3434）均检查 `peer_keyboard_enabled()`，定义在 2470，条件是 `keyboard && !disable_keyboard`。
- `libs/scrap/src/android/ffi.rs:283,307` 调 `MainService.rustPointerInput/rustKeyEventInput`（68、93），再到 `InputService.kt:124,276,322-444` 的鼠标、触摸 Pan、缩放和 `dispatchGesture`。API 24 起有手势，26 起走继续手势分支。还存在返回、主页、最近任务等全局动作，不应把已有输入开关当成“仅点击”。
- `InputService.kt:447-520,656-793`：API 33+ 用无障碍输入法、当前 `InputConnection.commitText/sendKeyEvent`；更早版本尝试焦点节点、`ACTION_SET_TEXT/SET_SELECTION`。焦点、控件、系统保护会影响结果。无障碍 `ctx` 为空不会完成输入。不能承诺密码框、所有 App、完整多指或所有输入法兼容。

### 4.3 停止、撤销和后台不是一回事

| 事件 | 当前实现 | 不能据此推出 |
|---|---|---|
| 客户端列表中不再有非文件、非终端条目 | `src/ui_cm_interface.rs:298-315` 请求 `stop_capture`；`MainService.stopCapture:632` 关闭帧开关和音频，API 34+ 可卸载 Surface 保留虚拟显示 | 每次远程会话结束都销毁了投屏授权 |
| 系统停止投屏 | `handleMediaProjectionStopped:435` 停采、释放显示并清 ready，`checkMediaPermission:694` 通知 Flutter；`server_page.dart:958` → `changeStatue:474` 更新状态 | 该回调本身同步撤掉了全部输入和连接；需要端到端验证 |
| 用户在 App 停服务 | `ServerModel.stopService:456` 调 `closeAll`、`stop_service`、`mainStopService`；`MainService.destroy:673` 释放 projection | 等同于系统投屏停止；`server_page.dart:619` 甚至有隐藏停止按钮的通用配置 |
| 划走任务、进程死亡或重启 | `MainService.onTaskRemoved:272` 只主动关闭出站；`onStartCommand` 返回 `START_NOT_STICKY`；`BootReceiver.kt` 检查偏好和权限后尝试启动服务，无投屏结果时仍走申请 | 划走一定断开入站，或重启会自动恢复授权 |

`createOrSetVirtualDisplay` 能对现存显示 `resize/setSurface`；失败时 `handleVirtualDisplayFailure` 请求新投屏并可能恢复采集。FamilyLink 应区分同一次投屏的旋转与授权结束后的新会话，后者不能自动恢复输入。

## 5. iOS 与改造边界

`src/lib.rs:11-25` 在 iOS 排除 `server`、`rendezvous_mediator`、`ipc`，保留 `client` 与 Flutter。`flutter/lib/mobile/pages/home_page.dart:55` 仅 Android 非 outgoing-only 时加 `ServerPage`。`flutter/ios/Runner/AppDelegate.swift` 处理插件、音频和 Rust 符号链接，`SceneDelegate.swift` 转发场景/URL，检查 `Info.plist` 及工程文件列表未见 ReplayKit 广播扩展。`src/ui_session_interface.rs:922` 的 iOS raw key 方法为空，但移动软键盘有字符串路径；`remote_page.dart:298` 有焦点恢复处理。不能把外接键盘、后台长连或 iOS 被控列作已支持。

| 决策 | 内容 |
|---|---|
| 原样复用 | 两端会话主循环、打洞与中继、已有加密算法、`scrap` 编解码与 QoS、Android 手势和采集原语、Flutter 远程画布、外部 hbbs/hbbr。 |
| 薄接入 | 移动首页/绑定与批准页，Rust 身份校验和连接授权、订阅与输入许可，Android 停止/权限生命周期、日志脱敏和系统密钥。必要时仅扩展端到端消息；不重写传输。 |
| 新增 | 在 `src/`、`libs/base`、`flutter/lib` 未检出 `familylink/family_id/family_member` 等对应实现；未见同时满足双向绑定、每次同意、撤销、单控制者与家庭可读审计的机制。新增独立业务层，不把地址簿或可信设备直接当绑定。 |
| 技术债及待证 | 全局能力与每连接许可混杂，采集和授权由多个入口改变，JNI 输入已脱离连接标识，旧文本路径有敏感日志。详见[风险分级](SECURITY_DESIGN.md)。 |

后续按[需求](PRODUCT_REQUIREMENTS.md)、[技术设计](TECHNICAL_DESIGN.md)、[里程碑与真机矩阵](DEVELOPMENT_ROADMAP.md)执行。本次不修改任何上述运行路径。
