# Standalone 云端加密发信 v1

对应提案 #24 的出站部分。iPhone 在新建信息和回复时使用同一条发送路径。端到端保护止于 Android。离开 Android 后仍是普通运营商短信，可能按段计费。系统报告发送成功只表示所有分段收到了成功的 SENT 回调，不能证明对方收妥或已读。

## 升级和首次使用

1. 暂停云端发送，核对旧请求。先升级 Relay，确认 `GET /healthz` 声明 `e2e_sms: 1`、`e2e_sms_out: 1` 和 `agent_command_routing: 1`。无需新增数据库、密钥或 APNs 配置。
2. 升级 Android Standalone 和 iPhone。按原有签名要求配置主 App 与通知扩展的共享钥匙串组。Android 必须有电话状态及短信发送权限、可用的短信功能和可明确识别的活动 SIM。
3. **即使已能加密收信，也需在可信网络重新进行一次云端配对**。核对设备和临时配对码，等待配对身份确认及新心跳。旧的收信记录没有发送授权。变更 Relay、重置凭据、删除配对或密钥不一致时，核对两端并重新配对。只在 iPhone 删除记录不能撤回已发出的命令。
4. 在 iPhone 选择目标 Android。多设备时请明确绑定一台。新建时检查发送卡，回复时可从「发送线路与联系人」重选。卡号或订阅变化、缺卡、重复映射或卡表过期时刷新并重新选择。云端模式只走 Relay。自动模式可以优先选择已经认证的直连，每次提交只选一条通道。
5. 中继受理后等待 Android 回执。发送失败、部分分段可能已发或结果未知时，请先核实再操作。重新点发送在保护期内只查询原云端请求。草稿保留在当前编辑界面，退出界面或进程后不保证恢复编辑内容。

旧 Relay、缺密钥、鉴权失败、无法认证卡表或回执时，新版 iPhone 不会改发云端明文。新版 Standalone 拒绝云端 `send_sms`，也拒绝经通话控制夹带的同名动作。旧客户端与旧 Agent 之间的 Relay 接口保留原行为，仍可能传输明文。未更新的 Android 无法抵抗恶意 Relay 伪造旧命令。混合版本请使用受信任的本地直连或完成升级。入站短信、通话、Watch 本地回复及独立 AVF Agent 沿用原协议。

回退前在 Android 禁用云端命令，核对待决请求并等待有效期及容差过去。撤销发信权限应在 Android 端清除配对凭据或用新的云端配对轮换密钥。系统已经接受的短信无法撤回。旧版应用不执行这里的安全检查。

## 信任边界

- 沿用本地加密配对的 X25519、HKDF 和 AES-GCM。iPhone 仅从目标 Agent 当前的钥匙串记录取同一设备的 `e2e_key` 和 VoWLAN 凭据，不尝试收信历史密钥或全局旧凭据。两者各 32 字节，按此顺序拼接作为 HKDF 输入。注册秘密只用于原有 Relay 鉴权及本地一致性检查，不提供发信权。
- Android 在处理加密配对声明时，从注册中取出两把密钥，在现有应用私有存储保存配对。另存当前发信授权的校验值 `SHA256(IKM || SHA256(UTF8(device_secret)))`。发信时要求当前注册的设备 ID 和 Relay 匹配收信密钥记录，校验值与仍有效的 VoWLAN 配对一致，且 Agent ID 匹配本机。只刷新推送注册不能建立授权。卡表本身是 Android 持有这组密钥且支持此协议的证明。
- 假设首次配对网络和两台设备可信。原有六位码参与密钥派生，不能抵御主动冒充配对端后的离线猜码。未提供端点失陷、恶意系统、密钥泄露、存储回滚或历史密文的前向保密保护。应用数据清除也会破坏防重状态。
- Relay 可看到 IP、注册鉴权、设备与 Agent 标识、命令类型、请求 UUID、时间、密文长度档、重试和进度包是否出现。原有通话心跳仍有设备号码、SIM 列表和默认卡等信息，通话命令仍可携带拨号信息。此次发送实际选中的卡、目的号码、内容、分段数和回执内容不在外层。出站不触发 APNs。Relay 可拒绝、重排、重放或丢弃消息。不要记录请求体或导出真实短信数据。

## 线协议

每个信封使用独立的随机 32 字节 salt 和 12 字节 nonce。HKDF-SHA256 派生 32 字节 AES-256-GCM 密钥，info 与 AAD 相同。AAD 为 UTF-8 固定串 `AirSIM/SMS-Out/v1`，随后依次拼接用途、iPhone device ID、Android agent ID、请求 UUID。每个字段前加四字节大端 UTF-8 长度，UUID 用小写标准格式。信封为无填充 Base64URL 编码的 `salt || nonce || ciphertext || tag`，tag 为 16 字节。字段均在加密前编码为 UTF-8 JSON。

| 用途 | 载体 | 认证的内容 |
| --- | --- | --- |
| `roster` | 心跳和设备状态的 `sms_out_v1`，UUID 为空串 | `time, slots`，沿用 Android 卡槽结构。提交前刷新，最多 8 项，有效 180 秒，未来容差 30 秒 |
| `send` | `POST /v2/commands/enqueue`，仅含 `device_id, device_secret, target_agent_id, type=sms_out_v1, command_id, box` | `number, body, account, slot, subscription, time`，末尾补空格至 512 字节倍数。普通数字号码可带前导加号，正文最多 2000 个 Unicode 标量 |
| `receipt` | WebSocket 或 `/v2/commands/complete` 的 `result.box` | `digest, code, segments`，补空格到 160 字节。digest 为原请求信封解码字节的 SHA-256，使用无填充 Base64URL |

所有时间为 Unix 秒。HTTP 拉取和 WebSocket 投递同一密文。Android 只接受过去 120 秒至未来 30 秒内的请求，外层过期时间不能延长该窗口。解密后验证唯一的 Telecom 账户、物理卡槽和订阅 ID。在系统调用前再次核对活动订阅、账户表、指定 SmsManager 的订阅、配对及命令配置。绑定发送不会切换到默认卡或交给其他进程代发。硬件换卡与系统调用不能原子化，无法区分 OEM 复用了所有相同标识的卡。

`accepted` 只表示中继受理。非终态 `progress` 中认证的 `submitted` 表示 SmsManager 调用已返回，随后等待逐段 SENT。中间包可能丢失或被最终回执覆盖。`completed` 回执仅在认证成功、请求摘要一致且 `code=sent` 时清草稿并写入已发历史。其余代码为 `permission, line, unavailable, failed, unknown`。无法认证或处理的请求只返回固定拒绝，不作为确定未发的证据。回执缺失、错配、中继过期或超时均不得推断成功。

## 防重和恢复

- iOS 在主线程串行登记提交，在受保护且排除备份的文件保存内容摘要索引、请求 ID、设备、线路摘要和可选密文。相同号码和正文跨线路保护十分钟，已确认成功防连点五秒。只有认证过的提交前拒绝可提前解除保护。未知时不自动重发，保护期过后手动提交会产生新请求。
- Android 在 noBackup 目录使用进程锁和文件锁，先同步写入未知状态，原子替换并同步目录，再调用系统，最后保存终态。只保存 ID、请求摘要、时间、状态和段数。重投相同请求返回重新加密的已知结果。相同 ID 不同摘要、时钟回拨超过 30 秒、状态损坏或写入失败均拒绝。最多 512 项，新请求写入时清理十分钟前的记录。崩溃可能留下未知或未发送，无法保证一定发送。
- 携带请求 ID 的 Standalone 局域网和蓝牙直发共享防重表，旧接口仍按原约定工作。直连有自己的认证与隐私边界，不经过这套云端信封。

## 本地复验

在 Apple Silicon Mac 上使用 JDK 17、Android SDK 35、apkanalyzer、Xcode、Node.js 22+、OpenSSL 3+。设置 `JAVA_HOME` 和 `ANDROID_SDK_ROOT`。在仓库根目录运行以下命令。

```sh
./android-standalone/test.sh
(cd push-relay-worker && npm ci --ignore-scripts && npm run check && npm test && npm run test:runtime)
./tests/sms-out/test.sh simulator
```

最后一项会新建一次性 iPhone 16 模拟器，默认 iOS 18.5，可用 `AIRSIM_TEST_RUNTIME` 指定已安装的兼容运行时。临时 CA 只加入该模拟器，测试退出时删除实例。仅传入合成配对材料和测试注册，不启用推送注册。通过 HTTPS 回环验证 iOS 提交、状态轮询及恢复，workerd 禁止外部请求。Android JVM 使用生产网关、配对存储逻辑、加密、防重和发送器，替换 Android 系统服务、设备身份、注册、双卡和 SmsManager。未覆盖实际设备配对、系统钥匙串授权、硬件换卡、蜂窝网络及收件人送达。

省略参数只跑跨语言检查，参数 `relay` 加跑隔离 workerd。公开合成向量位于 `tests/sms-out/vector.json`，输入为 64 个值为 83 的字节，Node 独立验证 Swift 请求和 Java 回执。参数 `--generate-vector` 可用新的随机数和时间刷新样本。
