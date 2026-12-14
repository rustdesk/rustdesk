# FamilyLink 增量技术设计

状态：**建议方案，尚未实现**。以[源码审计](ARCHITECTURE_AUDIT.md)的符号和调用链为基线；下文 `familylink`、文件布局、字段、接口和时间参数均为提案，不是现有 API。目标对应[产品需求 F01–F10](PRODUCT_REQUIREMENTS.md)。

## 1. 选择：独立的 Rust 家庭服务，不改 hbbs/hbbr

| 选项 | 优点 | 成本与安全边界 |
|---|---|---|
| 修改 hbbs，必要时联动 hbbr | 早期过滤寻址请求；能直接利用注册状态；少一个运维入口 | 另一个仓库和共享协议需同步升级；信令服务持有家庭数据；中继看不到所有 P2P 会话；已有直连仍须端上拒绝。服务器许可不能代替本机确认。 |
| 独立业务服务 + 原版 hbbs/hbbr（推荐） | 业务接口、数据库、密钥和发布周期独立；不改变打洞、编解码、转发；可单独备份和升级 | 增加 HTTPS 服务和身份映射；业务在线不等于远控可达。接入点必须把请求和真实连接绑定，服务不可用时牺牲可用性。 |
| 仅本机配对 | 没有额外数据库，可低成本验证引擎 | 难处理远距离请求、统一撤销、成员移除、丢机与多设备一致性；只用于内部基线，不能作为完整 V0.1。 |

**分工**：家庭服务决定“这台设备是否有资格向对方请求”；被控端 Rust 决定“当前哪条连接能看到画面、执行什么”；Android 决定“当前系统是否允许投屏和执行动作”。三者相交，任一方只能进一步限制。服务端不搬运屏幕、不执行输入、不取得设备私钥。控制端不能自行宣布已获批准。

## 2. 模块和最小接入面

| 边界 | 拟新增或薄接入位置 | 责任与不能做的事 |
|---|---|---|
| 端侧业务 | 新 `src/familylink/`，按实际需要拆为配对、业务客户端、会话策略、审计；根 `Cargo.toml` 和 `src/lib.rs` 提供默认关闭的 `familylink` feature | Rust 持有绑定信息、设备校验、请求、权限及期限；纯策略无需 Tokio 或 Flutter。仅确需跨客户端 crate 的类型放 `libs/base`；新选项仍从 `base::config::keys` 引入。 |
| 管理面 | 新独立 Rust 工程，建议单独仓库，单进程 HTTPS API + SQLite | 保存最小身份、邀请、绑定、请求、租约、撤销、事件。先用前台轮询或长轮询，停止等待即停止轮询；不为首版引入推送、Redis、MQ 或独立网关集群。 |
| Flutter | 新 `flutter/lib/mobile/` 下独立家庭页面与模型；`home_page.dart` 按构建能力选择，复用 `remote_page.dart`、`input_model.dart` 和画布 | 绑定、请求、批准、状态和停止入口，只向 Rust 发用户意图。禁止把 Dart 布尔值当许可，禁止通过设置切回通用被控。 |
| Rust 连接层 | `src/client/io_loop.rs`、`src/client.rs`、`src/server/connection.rs`，必要时 `src/server.rs` | 控制端验证通道和目标公钥，被控端验证发起者、收窄登录、订阅和消息。仅薄钩子，保留原有登录范围、限流与连接清理。 |
| 跨端桥 | `src/flutter_ffi.rs`、`flutter/lib/web/bridge.dart`，Android `ffi.kt` | 仅传递必要事件、状态快照和本机决定。手写 Dart 包装及 Web 不支持分支，不在共享 Dart 中调用 JS；遵守 `AGENTS.md`，不本地运行 FRB codegen、不提交生成物。 |
| Android | 独立产品构建资源与平台适配，薄接 `MainActivity.kt`、`MainService.kt`、`InputService.kt` 和 Manifest | 系统授权、前台服务、生命周期、通知停止、投屏释放、手势执行前本机检查、Android Keystore。复用已有 `ImageReader/VirtualDisplay`、手势；不用 Kotlin 处理成员关系或网络协议。新增 JNI 只能在 `ffi.FFI` 声明，Rust 导出 `Java_ffi_FFI_*`，反向用传入的 `GlobalRef` 和 `@Keep`。 |
| iOS | 先复用 `flutter/ios/Runner`；确有缺口再加最小 Swift 适配 | 控制端密钥使用 Keychain/可用的系统密钥服务、必要的前后台回调；不移植被控服务，不新写视频播放器。 |

**兼容约束**：常规构建 feature 关闭时执行现有代码。家庭包的 Rust、Dart、Android 构建标识和应用数据目录须一致，发现混装、缺策略或不支持版本就拒绝被控，不降级为普通 RustDesk。独立 applicationId、签名和 iOS bundle ID；不继承通用客户端已有永久密码、自动启动或 API 地址。`AGENTS.md` 要求不改共享 trait 或让无关调用方传占位参数。Rust 使用已有运行时，不跨 `.await` 持锁；持久化和系统阻塞操作移到阻塞线程；按包事件不写高频日志。

## 3. 连接如何和本人批准绑定

### 3.1 身份与初始化

- `instance_id` 标识自建信任域，`principal_id` 标识成员，`device_id` 标识一次安装，`rd_id` 是可变寻址信息。保存**两种不同的公钥关联**：设备业务签名公钥；被控端 RustDesk 身份公钥指纹。另有部署级 hbbs 公钥和业务 HTTPS 信任配置，不相互代用。
- V0.1 一个本地身份可先只挂一台设备。设备生成签名密钥，注册时签服务随机挑战；首次绑定在双方可信渠道核对包含实例、双方公钥、角色、目标 RustDesk 身份的摘要，两端分别确认后本地固定对方信息。手机号、`my_name`、`my_id`、`hwid`、IP、上游可信设备 token 都不单独作为身份。
- 双方签名确认的绑定允许**发请求**，不发长期输入凭证。V0.2 家庭名册只约束候选集合，管理员不能代替父母绑定。服务器重分配 ID 时先核验原密钥及签名更新；密钥变化走重新绑定。

### 3.2 首版时序（先确认意愿，再启动通用引擎）

1. 父母打开等待页，仅联系业务服务，无投屏、无可操作入站。子女用已认证设备创建限时请求，明确来源、目标、期望只看；携带请求签名。服务校验绑定、设备状态和并发。被控端再以本地固定公钥验证，未知来源静默拒绝。
2. 老人在本机选择“只允许查看”。Rust 记录仅对该请求有效的决定；Kotlin 再申请 MediaProjection。系统拒绝、超时或服务失败即撤销。已有 `init_service` 会绑定并可能先启动 Rust，故必须从进程启动起默认拒绝，而非等投屏回调才安装策略。
3. 系统投屏 ready、通知可用后，父母端向服务报告“可以建连”，控制端才用原有 ID 连接。这让人等待发生在 `LOGIN_GRACE` 之前。连接成功不等于准入：控制端在 `Client::start` 返回后校验 `is_secured` 和返回的目标公钥指纹；被控端在 `Connection` 早期也拒绝未安全的流。无 `ContinueInsecureConnection`、无限制直连 IP 或其他实例回退。
4. **关键缺口**：现有 `LoginRequest` 没有家庭设备持钥证明。仅靠在业务服务领取票据，再按 `my_id` 匹配，不能证明实际连接来自获准设备。建议最小验证原型：在 `libs/base/protos/message.proto` 的 `Hash` 和 `LoginRequest` 各增加一个可选的、带版本的家庭扩展，分别承载连接挑战和签名响应；不改 `hbb_common`、`RendezvousMessage` 或视频格式。字段号实施前查冲突，检查 Rust 全量构造、Java lite 生成和旧端未知字段兼容。**这不是已存在的字段。**
5. 被控端在已加密的当前连接内产生独立强随机挑战，只在线内存保存，绑定本次请求和连接；不能用现有 `Config::get_auto_password(6)` 的登录 challenge 代替。控制端仅对与自己待处理请求、已固定目标一致的上下文签名。签名覆盖版本/用途、实例、请求、两端设备与目标 RustDesk 公钥摘要、请求范围、到期、连接随机数；使用确定性编码和平台支持的标准签名库。原型需评审通道绑定和重放，未通过不开放远控。禁止借用密码、用户名、剪贴板或聊天字段。
6. `Connection::on_message` 处理首个登录时先验证证明和目标、只允许普通屏幕类型；验证后原子消费一次性请求并获得短租约，将本地同意关联到该 `Connection`。校验必须早于通用 CM 弹窗和非屏幕副作用，并在 `send_logon_response_and_keep_alive` 进入授权前复核；任何点击、旧密码、切换方向、2FA、可信设备、重连路径均不能代替该条件。通用批准逻辑只在同一已验证请求下使用，不写全局“允许下一连接”。
7. 只在批准范围内订阅画面。`ServerModel.sendLoginResponse` 与 `MainService.rustSetByName` 两个启动入口都须服从同一决定；家庭模式以实际采集成功为准。必须核实禁止音频采集、剪贴板及自动录制，而不只是不显示按钮。控制端按首帧进入查看态。需要操作时走**独立**的本机二次确认，初版通过业务请求更新同一会话范围，不能由远端设置 `enable-keyboard` 提权。
8. 用户停止、锁屏、投屏停止、被控任务划走、断连、超时或撤销：本机先禁止输入和输出并废弃当前许可，再关连接/订阅、释放 projection 和通知，最后同步结束记录。处理重复、乱序和迟到回调，不等 HTTP 回应才停止。新连接必须新请求；只在未断开的同一投屏内复用旋转显示。

**协议决策门**：先验证上述最窄增量能否复用 `handle_hash`、`create_login_msg`、`on_message` 和现有确认路径；核验所有登录重试和异步签名时机。普通包即使忽略未知字段也不得成为家庭端认可的对端；家庭控制端收不到家庭挑战必须断开。若需要重构共享会话或无可验证签名能力，暂停该路径评审，不改成 ID 白名单替代。

### 3.3 权限状态与故障语义

| Rust 业务状态（拟） | 允许的操作 | 进入下一状态的条件 |
|---|---|---|
| 空闲 / 等待 | 本地管理、接收请求 | 有效已绑定请求 → 待确认 |
| 待确认 | 本人拒绝或同意查看 | 本人同意 → 待系统授权；取消、120 秒届满 → 结束 |
| 待系统授权 / 建连中 | 仅系统流程和握手 | 投屏就绪、加密、签名、原子领取、租约及本机批准全部成立 → 只看 |
| 只看 | 画面与必要控制消息 | 独立本机许可、无障碍可用、受支持上下文 → 可操作 |
| 可操作 | 限定点击、滑动、普通文本 | 收回操作或无障碍断开 → 只看；不可确认安全上下文时停止输入并按敏感策略结束 |
| 结束 | 清理、报告原因 | 终态，不接受重试恢复；新请求使用新标识 |

运行时策略用 `原有权限 ∩ 家庭绑定上限 ∩ 本次本机批准 ∩ 系统能力`。在 `peer_keyboard_enabled()` 相关三条 Android 分支和其它有副作用的消息入口限制范围，禁止通用设置扩权。JNI 现有指针接口无连接 ID，**先在 Rust 按连接验证**；Kotlin 只做本机安全闸及待执行手势/延迟任务失效检查，不能只在 `MainActivity` 更新 UI。只有一个活动协助者；首版不同会话不共享授权、输入队列或首帧缓存。参见[安全设计](SECURITY_DESIGN.md)。

## 4. 家庭服务契约（拟）

所有接口属于独立 HTTPS 源 `/v1`，不是 `api-server`。首次自建通过一次性管理初始化创建所有者，关闭开放注册；新身份用限时邀请引导注册，未被确认前只能完成本次绑定。API 使用设备挑战换短会话，认证主体从服务端上下文取，拒绝跨实例或越权目标。服务不替端上签本机决定。

| 操作示例 | 输入与产物 | 约束 |
|---|---|---|
| `POST /challenges`、`POST /devices`、`POST /sessions` | 注册凭据、设备公钥、挑战证明 → 设备标识/短期登录态 | 挑战限时单用、按设备和来源限速；账户登录态与协助会话分离 |
| `POST /invites`、`POST /invites/redeem`、`POST /bindings/{id}/confirm` | 用途、目标、角色、随机邀请、双方确认签名 → 活动关系 | 邀请只显示一次，秘密放请求体而非 URL；双方确认后激活 |
| `GET /devices`、`PATCH /devices/{id}`、`DELETE /bindings/{id}` | 显示名、备注、最后心跳、撤销结果 | 仅关系内可见，个人备注仅本人可读；撤销幂等 |
| `POST /requests`、`GET /requests?cursor=…`、`POST /requests/{id}/decision` | 绑定、签名、动作 → 请求 ID、截止、版本和本人决定 | 拒绝/取消为终态；请求操作只能关联当前查看会话 |
| `POST /requests/{id}/claim`、`POST /assists/{id}/renew`、`POST /assists/{id}/end` | 被控端提交已验证请求摘要 → 唯一活动会话、租约、终止原因 | 每次复查绑定及成员状态；重复提交同一幂等键返回同结果，不签发第二份授权 |
| `POST /families`、`DELETE /families/{id}/members/{member}`、`GET /events` | V0.2 起名册与授权范围内的历史 | 成员移除同一事务吊销相关绑定、请求和续租资格 |

写请求带唯一幂等标识和预期版本。认证失败 401；无权查询的对象统一不可见；冲突 409；本人可见的过期请求 410；节流 429。前台心跳建议 30 秒，90 秒无心跳标离线，服务不可达标未知。活动会话另用 10 秒续租、最长 30 秒租约；服务端主动通知作为加速，客户端按单调时钟硬截止。检测到业务链路丢失先停输入；已知数据链路断开直接结束。所有时限都是初值，不是现有 RustDesk 参数。

## 5. 持久化和并发

单节点家庭部署用 SQLite（启用外键、事务、受限持久卷），无第二个写节点。多实例并发或高可用确有需求再迁 PostgreSQL。与 hbbs 数据库完全分离。以下为逻辑表及关键列，并非已经生成的迁移：

| 表 | 主键和关键列 | 约束 |
|---|---|---|
| `principals`、`devices` | `principal_id`；`device_id, owner_id, signing_pk, rd_id, rd_pk_hash, name, status, last_seen_at` | 公钥唯一；owner 外键；状态撤销不复用。控制端不要求有被控 ID |
| `families`、`memberships` | `family_id, owner_id`；`family_id, principal_id, role, status` | 复合主键；成员资格与设备同意分开；V0.1 可仅保留直接绑定 |
| `invites` | `invite_id, purpose, issuer_id, family_id?, token_digest, expires_at, used_at` | 摘要唯一；事务条件更新只消费一次，未核对不激活 |
| `bindings`、`device_notes` | `binding_id, family_id?, helper_device, host_device, max_scope, version, status, helper_confirmed_at, host_confirmed_at`；`owner_id, device_id, note` | 有向关系，活动设备对唯一；家属不能替本人确认；备注分开 |
| `requests` | `request_id, binding_id, binding_version, action, assist_id?, state, expires_at, decision_at, version` | 状态条件更新；索引目标关系和待处理状态；拒绝后不能再次批准 |
| `assists` | `assist_id, request_id, host_device, scope, started_at, lease_until, ended_at, reason` | `request_id` 唯一；对 `ended_at IS NULL` 的 `host_device` 建部分唯一索引 |
| `audit_events` | `event_id, assist_id?, actor_ref, subject_ref, kind, result, at` | 随机事件 ID 去重，按参与者和时间查询；不含内容 |

`claim` 用同一写事务重查绑定版本和请求期限、关闭已过期的旧会话、条件消费请求、插入活动行及事件；任一步失败整体回滚。并发领取只有一人成功。续租不得越过 15 分钟硬上限。解绑先在本机拒绝旧关系，再同步撤销；离线未确认显示“本机已停，等待同步”。恢复备份后所有未结束请求和租约置无效，重新核验绑定，不复活旧设备。端上只持久化密钥引用、已核对关联、撤销和最小历史，不持久化可恢复控制的许可或投屏 Intent。

## 6. 自建部署与升级

1. 先按 [OSS Docker 文档](https://rustdesk.com/docs/en/self-host/rustdesk-server-oss/docker/) 部署同一已核验版本的 `rustdesk/rustdesk-server` 两个容器，命令分别为 `hbbs`、`hbbr`，外网中继地址须从双端可达。固定镜像摘要并记录源码版本；先验 1.1.16 与当前客户端的注册、P2P 和强制中继，不能把源码 tag 当成已测镜像。
2. 移动原生基线开放 hbbs TCP 21115、TCP/UDP 21116，hbbr TCP 21117。未提供 Web 时不开 21118/21119；不为此开放 21114 或手机直连监听。按官方说明持久挂载服务数据目录到 `/root`，初始化后核对两服务所需密钥，设备只获公钥；独立隔离家庭数据库和管理凭据。
3. 家庭 API 独立域名、TCP 443、有效 TLS、独立卷；数据库不映射公网。客户端写入 ID/Relay/key 与独立业务地址；在家庭包显式限制通用 API 心跳、审计和公共服务器回退，检验冷启动拒绝配置错误且没有意外出站。不能仅依赖 `api-server` 空值，原因见[审计第 3 节](ARCHITECTURE_AUDIT.md)。
4. Compose 提案包含健康检查、最小日志、资源上限、卷备份和回滚说明。部署后从不同网络验证：注册、只看、允许操作、停止、强制中继、服务重启后公钥保持、撤销生效。业务服务故障不回退到通用密码；中继故障允许既有已验证直连按租约继续，不绕过认证。
5. 分开升级上游客户端、外部服务器和业务 schema。先备份，灰度复验旧包隔离、两端签名和消息兼容，再放量；回滚服务只恢复兼容数据，不能关闭策略作为降级。开发顺序见[路线图](DEVELOPMENT_ROADMAP.md)。
