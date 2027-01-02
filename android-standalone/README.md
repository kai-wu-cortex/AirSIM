# AirSIM Android Standalone

[首次配置](#安装与首次配置) · [自建 Relay 与熄屏检查](#自建-relay-与熄屏检查) · [构建与测试](#构建与测试) · [通话诊断](../docs/android-agent-audio-detection.md)

[0.9.14（163）发布说明](../docs/releases/0.9.14.md) · [下载 Standalone APK](https://github.com/kai-wu-cortex/AirSIM/releases/download/v0.9.14/AirSIM-Android-Standalone-0.9.14.apk)。使用扫码版自建 Relay 时，请同时更新 iPhone 和服务器。

## 0.9.14 的改动

- 本机短信和彩信发送后，保留系统返回的真实回执，修复已发送却显示失败的问题。
- Android 10 在发送前跳过不兼容的 UID 0 通道。通话音频权限设置不变，短信发送结果不确定时不会重复发送。
- 在支持检测的小米系统上，短信列表会提示「通知类短信」权限受限，可前往设置核对。仅在用户确认后尝试辅助开启。
- 保留原配对。普通 Relay 模式下，更新两端并恢复一次已认证直连，可自动核对短信密钥。此后更换 Wi-Fi 或使用蜂窝数据无需再次配对。

## 0.9.13 的改动

- **Android 17 通话**　修复部分手机在虚拟免提不可用、回到普通 PCM 时卡在 N4 媒体握手的问题。Android 14 起，播放端会核对音轨所属的进程和软件包。较早的系统沿用原来的播放方式。
- **防回声（默认关闭）**　在「设置 → 音频与权限 → 音频兼容性」手动选择「防回声 · 最低音量并静音本机麦克风」。iPhone 接管已接通的电话后，安卓将通话音量降至最低非零档，并检查本机麦克风是否已静音。最低档仍可能有听筒声。若对方听不到你说话，请切回「自动适配」。挂断、远端连接中断或切换策略后恢复原来的麦克风和音量状态。
- **VoWLAN 配对**　两台手机接入同一 Wi-Fi，或让 iPhone 加入安卓热点。安卓打开「一次性配对」，iPhone 打开「自动发现配对」。[靠近配对](../docs/nearby-pairing.md)用蓝牙发现附近设备，核对两端六位数字后分别确认，通话仍走 VoWLAN。蓝牙不可用时可改用[局域网发现](../docs/private-wlan-discovery.md)或手动输入地址、端口和一次性配对码。
- **双卡短信**　接收时核对系统提供的订阅、卡槽和收件本机号码。信息冲突时保留短信并将接收卡标为未知，不按默认卡或发件人推断。发送时若指定的卡已失效或无法唯一匹配，会提示重新选卡，避免从另一张卡发出。
- **Shizuku 重启**　服务断开后，旧音频桥会等到系统通话和 PCM 会话都空闲再释放资源，方便新服务接手。若重启后仍提示音频桥被占用，请等本次通话结束，再检查 Shizuku 授权并重试启动音频桥。

建议同时更新 Android 和 iPhone 以使用靠近配对和完整的收件卡信息。已发布安装包请查阅 [GitHub Releases](https://github.com/kai-wu-cortex/AirSIM/releases)。

2026-11-08：[Apps v0.9.8.24](../docs/releases/0.9.8.24.md)，Android Standalone `0.9.8.24（135）`。包含云端音频缓冲、兼容端短信加密、SIM 与未接通知和运营商语音开关；AVF Linux Agent 未更新，不能仅通过更新 Bridge 获得新媒体能力。发布及实机验证范围见说明；以下旧版本记录保留追溯。

## 通用安卓应用与机型适配

AirSIM 是统一的安卓应用，不区分三星版、Redmi 版或其他厂商版本。Standalone 使用统一包名 `com.airsim.phonecontrol.standalone`、版本序列与发布包，内置各机型适配；运行时依据设备能力、系统版本和已验证的机型条件选择音频路径。用户无需根据手机品牌选择 APK。

应用名称、对外版本名与发布 APK 文件名不加入手机品牌或型号。机型名称仅用于内部适配、兼容性提示和测试记录；Debug / Release 表示构建与签名用途，不表示厂商版本。已有测试包的 `redmi9-debug` 后缀及设备测试目录是历史调试命名，不是独立产品或更新渠道，后续构建采用统一命名。

新增机型适配与现有适配一起交付；未验证的能力不因统一打包而宣称全机型支持，应在 Agent 检测中准确说明限制。

未发布试验性适配：Redmi 9（lancelot / mt6768）显式选择通话下行端口、匹配上行原生 PCM 格式，并诊断系统采集静音。用户已在 Debug 129 + Shizuku 13.5.4 上确认双向可听；Debug 130 新增的运营商早期媒体仍待真机验收。[适配与测试说明](../docs/android-redmi9-pcm-adaptation.md)。

### Standalone 界面（0.9.13）

| 页面 | 常用操作 |
| --- | --- |
| 状态 | 右上角进入 iPhone 配对。点连接路径查看详情，在「来电提醒」选择 iPhone 优先或两端提醒。点「通话诊断」查看当前或上一通电话。 |
| 通话 | 在拨号盘上方选择通话卡，右上角打开联系人。点「最近通话」可搜索或筛选未接来电。 |
| 短信 | 会话旁的 SIM 标记对应最新一条消息，蓝点表示有未读消息。系统无法确认卡槽时省略标记。右上角菜单可管理默认短信应用。 |
| 调试 | 在「当前通话」和「上一通」之间切换，点 N1–N9 的任意一项查看证据。右上角可刷新和导出，底部「调试工具与日志」保留筛选、实时日志和故障报告。 |
| 设置 | 在「连接与服务」查看自建 Relay 和蓝牙认证，在「电话与短信」选择默认应用和通话卡，在「音频与权限」管理音频桥、后台运行和音频兼容性。 |

「已配对」表示保留了配对信息。「VoWLAN 已就绪」只代表本机服务满足使用条件。通话期间可在「调试」查看实际媒体通道及上下行结果。详见[检测规则与实机验收清单](../docs/android-agent-audio-detection.md)。

## 自建 Relay 与熄屏检查

1. 在 iPhone「设置 → 设备 → 云端 Relay」打开「使用自建 Relay」，复制部署提示词，粘贴给有服务器权限的 AI，也可按 [Docker 自建指南](../push-relay-worker/self-hosted/PRIVATE-RELAY.md)手动部署。二维码由 **iPhone** 在「云端 Relay」扫描，安卓使用已配对的本地连接接收配置，无需手填设备 ID、Apple 凭据或短信密钥。
2. 两端连同一 Wi-Fi，打开 Standalone 并让本地网关可达。已有支持云端的配对时，在 iPhone 确认同步。尚未配对时，先在 iPhone 确认配置，再从安卓「状态」开启一次性配对，在 iPhone 添加设备并允许云端连接。
3. 在安卓「状态 → 云端 Relay」或「设置 → 连接与服务 → 云端 Relay」看实时状态。iPhone 上显示「安卓回执未确认」时，保持同网并在 iPhone 点「重试同步到安卓」。若缺少收件加密密钥，自建模式暂停上传，不能靠修改默认 SIM 解决。
4. 验证云端时先在 iPhone 选择「云端」，避免同网时自动走 VoWLAN。正常接通后再让安卓熄屏超过 3 分钟，使用 iPhone 前台观察不同时间点的心跳，重复测试来电和短信。最后单独验证 iPhone 锁屏提醒。
5. 更换自建 Relay 前，先补收短信并更新所有关联的 Standalone 手机。保持同一 Wi-Fi 和本地网关在线，在 iPhone「服务器配置 → 更换自建 Relay」扫码。安卓会在领取新码前检查原配对和短信密钥，确认新服务器可达后再保存。若中断，在 iPhone 点「继续更换」或「退回上一个自建 Relay」。请保留旧服务器直至确认新配置可用。

| 观察结果 | 下一步 |
| --- | --- |
| 最近心跳超过 150 秒，亮屏又恢复 | 新版 Standalone 亮屏约每 120 秒、熄屏约每 60 秒尝试上报。在「设置 → 音频与权限 → 后台运行」检查系统的自启动、后台联网和电池限制。部分机型可单独给 AirSIM 设为无限制，可能增加耗电 |
| 心跳正常但接听或挂断延迟 | 查看「控制指令」和「诊断详情」。自建服务可通过已认证的命令连接发待机探测，探测不会刷新安卓的实际心跳 |
| 能接通但单向无声 | 对照「调试 → 当前通话 / 上一通」的 N4 媒体握手、N5/N6 下行、N7/N8 上行，检查音频桥和通话权限。可导出脱敏流程与诊断日志 |
| iPhone 前台收信，锁屏没提醒 | 扫码版默认前台收取。到 [iPhone 端](../iOS/README.md#自建-relay-与官方唤醒)分别自检唤醒网关和自建 Relay，核对通知权限及网关授权。安卓只需同步 Relay 地址，模拟开关不修改真实配置 |

切回原服务器前，保持两台手机同网，在 iPhone 关闭「使用自建 Relay」，确认「切回普通 Relay」。多台安卓要分别核对心跳和恢复回执。完整 APNs 服务的注册恢复步骤见下文，扫码模式无需进入 Dashboard 操作。

<details>
<summary>较早的发布与候选记录（保留当时的版本和验证范围）</summary>

2026-10-31 发布准备：[Apps v0.9.8.20](../docs/releases/0.9.8.20.md)，Android `0.9.8.20 (125)`，配套 iPhone build 152。包含认证网关 Push POST 允许规则修正；正式包沿用原签名，后台接听与 OEM 音频仍需真机验证。下文旧候选说明保留历史追溯。

反馈仅支持用户在设置页面主动点击上传，不支持自动上传。客户端在收集日志及进入上传队列前拒绝非手动触发；Relay 接收端也拒绝非手动反馈。本轮为未发布改动，需安装新版并部署 Worker 后生效。[手动反馈策略](../docs/manual-feedback-policy.md)。

2026-10-20 发布：[Apps v0.9.8.8](../docs/releases/0.9.8.8.md)，Android `0.9.8.8 (102)`。推荐 Android 10–13 用户升级；包含配对时钟校正、双卡短信/卡槽、KernelSU Root 通道、私有网段与可配置端口、VoBLE 静音修复。双 SIM、Root 与问题设备双向声音仍待实测；下文旧候选记录为历史依据。

0.9.8.1 新增应用更新入口：首次安装／升级启动展示离线版本说明；「设置 → 关于」可重看并检查 Standalone APK 新版。前台每日最多自动检查一次（失败也限频），与 Linux Agent 更新分开，不自动下载或安装、不修改配对或通话。[说明与验证边界](../docs/app-updates.md)。

未发布安卓候选 `0.9.8.1（94）`：保留臻情最低非零音量策略；修复播放初始化失败时采集资源未释放、关闭事件覆盖原始 PCM 失败原因的问题，TXT 增加启动阶段／错误码／异常类别。华为 BLA-L29 Android 10 的实际系统失败原因及双向声音仍待真机验证，不将此包标为华为已修复。[三份日志的处理与测试边界](../docs/android-pcm-startup-failures.md)。

未发布安卓候选 `0.9.8.1（93）`：针对臻情 Zhenqing／TYH123U Android 13，避免静音通话流时连带压低下行 PCM，改为最低非零音量并保持采集流未静音；挂断恢复原状态，三星策略不变。最低档不等于完全静音，报告问题设备仍待真机复验。[日志依据、测试及限制](../docs/zhenqing-android13-call-audio.md)。

本轮版本为 [0.9.8（92）](../docs/releases/0.9.8.md)，推荐 Android 10–13 用户升级 Standalone。新增设备归属回执、认证后的蓝牙通话序号查询与重复拨号保护；两端均需更新。正式 APK 沿用既有证书；不要卸载清数据。后文 91 及更早版本为历史记录，多设备、最新音频与后台行为的真机边界见发布说明。

当前发布版：[0.9.7.2（91）](../docs/releases/0.9.7.2.md)，推荐 Android 10–13 用户升级。包含下述候选改动、VoBLE 解码通话 ID 归属修正及三星接通后最低音量策略；最低档不代表静音，91 实际降音量与双向语音效果仍待真机复验。正式 APK 沿用原发布证书，不能覆盖不同证书的调试包。以下旧候选记录保留用于追溯。

工作区候选构建为 `0.9.7.1 (86)`，尚未发布；build 81 仍为下文正式发布基线。候选版在「设置 → 关于」显示实际安装 APK 的版本号与 versionCode，并提供 GitHub 仓库与版本发布页入口。

build 86 将 Shizuku 本机通话静音绑定到已确认的唯一远程通话和就绪 PCM 链路，而不是仅依赖“远端静默”设置。VoWLAN／VoBLE／Standalone 云端接管后自动静音，通话结束、链路中断或服务销毁时恢复原状态；不修改麦克风和 PCM 增益。蓝牙 PCM 中断但控制连接尚在线时也释放静音。[行为、日志和真机验收边界](../docs/remote-call-local-output-mute.md)。

build 85 在后台 VoWLAN 前台服务观察 Wi-Fi 变化，合并网络通知后重发发现广播，不要求打开安卓界面、不为广播恢复重启现有通话 Socket；支持断线后取得相同 IP 的情况。[同网恢复机制与真机验收边界](../docs/vowlan-network-return.md)。

build 84 新增远程通话音频 Watchdog：每 2 秒复检系统静音状态，绑定已确认的远程通话 ID，有限次修复后复检；“Debug 诊断 → 保存音频 Watchdog TXT”可保存脱敏 VERBOSE 日志。[安全限制与测试说明](../docs/sms-deletion-audio-watchdog.md)。

build 83 新增[手动 IP＋配对端口](../docs/manual-ip-pairing.md)，可通过局域网或 Tailscale IPv4 配对，不依赖广播。通话控制和 PCM 仍经 Android 的认证网关，Linux／Shell 内部接口不对外开放。真实 Tailscale 两端验收尚未执行。

AirSIM Android Standalone 是推荐的 Android 端部署方式：它把原本运行在 Android AVF Linux 中的 Agent 合并进 Android 前台服务，形成单一 APK。安装后不再需要 Linux Terminal、Debian、AVF 私网、`airsim-installerd`，也不再监听 Agent / installer 的 `8575`、`8576` 端口。

**[Android 10–13 修复版 0.9.7.1（81），推荐安装](https://github.com/kai-wu-cortex/AirSIM/releases/tag/v0.9.7.1)**。正式签名构建沿用原证书与包名，可保留数据覆盖升级；不要先卸载。其他证书的调试版/重签版不能直接覆盖。本版不更新 Linux AVF Agent 或 Relay；iOS build 81 另行通过 Xcode 上传 TestFlight。

本次修复针对旧系统缺失的 Java I/O 和数组转换方法，不代表所有 Android 10–13/OEM 音频适配均已通过。Redmi Android 12 已保留数据覆盖安装，用户确认 VoBLE 配对正常，并在本轮云端通话中反馈挂断 UI 不再重现、声音更稳；vivo Android 11 已定位报告但未复测，Android 10、13 和 realme（真我）尚未实测。完整范围、签名和验证边界见[发布说明](../docs/releases/0.9.7.1-android10-13.md)。

Standalone 复用 [`android/phone-control-app`](../android/phone-control-app/README.md) 的 Telecom、短信、VoWLAN、配对与 Shizuku 管理代码，以及 [`android/phone-audio-bridge`](../android/phone-audio-bridge/README.md) 的通话 PCM 桥。独立 Manifest 使用包名 `com.airsim.phonecontrol.standalone`，因此可与旧 AVF 版并存安装；但同一时间只能有一个 App 持有默认电话角色和 Shizuku PCM 会话。

</details>

## 内置能力

- Relay 设备注册、按屏幕状态调度心跳、WebSocket 云端命令与 HTTP 补漏。
- Android Telecom 拨号、接听、拒接、挂断、DTMF 和系统短信发送；
- 来电 Push、通话生命周期以及单路云端 PCM 媒体编排；
- 云端 PCM 抖动优化将采集/收发解耦，限制旧语音积压，并在 WebSocket 重连后重新启动媒体；策略与真机验收边界见[云端 PCM 抖动处理](../docs/cloud-pcm-resilience.md)；
- VoWLAN 本地控制和 PCM 链路；
- VoBLE 蓝牙本地控制和加密 G.711 μ-law 双向音频链路；
- 原 Agent `/api/health`、`/api/android/status`、通话和音频配置接口的进程内兼容层；
- 小米 HyperOS 默认电话角色引导，以及在系统角色界面不可用时通过已授权 Shizuku 设置默认电话 App；
- 非三星设备通过 Android `TYPE_TELEPHONY` 音频设备选择通话上下行，三星设备继续使用其语音 TX 路由。
- 默认电话角色的来电提供独立锁屏通话界面及接听/拒接通知动作；通话中可从通知返回界面挂断。Android 端保持静音转送策略，不因显示界面而自动切回本机听筒。

VoWLAN 的 `/api/calls/answer`、`/api/calls/reject`、`/api/calls/hangup` 接受可选 JSON `call_id`，值应为 `/api/calls/status` 中当前通话的 `id`。携带 ID 时只操作该通话；ID 过期或不匹配时拒绝执行，不会改选另一通。未携带 ID 的旧客户端保留当前通话兼容路径。

## Relay 设备记录被删除后的自动恢复

本节讲完整 APNs 部署。扫码版不公开 Dashboard，恢复入口在 iPhone 的「云端 Relay」。

Relay 上的设备记录可能被删除（Dashboard「删除设备记录」、批量清理或每日清理离线设备）。之后心跳、命令拉取或命令通道收到 HTTP 401 时，内置 Agent 会在下一轮重新提交同一份注册（`/v1/devices/register`），不需要重启 App 或重新配对：

- 只有 HTTP 401 触发；429、5xx 和断网仍走原有重试。
- 第一次立即重新注册；之后两次之间至少间隔 1、2、4……分钟，封顶 60 分钟；任一次心跳成功后复位。重新注册请求失败时不会每轮重试，而是等下一个窗口。
- 日志事件为 `standalone_relay_reregister reason=unauthorized`，成功后接着出现 `standalone_relay_registration_synced`。
- 查看状态，或在真机上模拟一次 401（只有具备 DUMP 权限的 adb/shell 能调用）：

```sh
adb shell dumpsys activity service com.airsim.phonecontrol.standalone/com.airsim.phonecontrol.StandaloneAgentService
adb shell dumpsys activity service com.airsim.phonecontrol.standalone/com.airsim.phonecontrol.StandaloneAgentService simulate-unauthorized
```

输出为一行 `relay_recovery pending=… resyncs=… delay_ms=… next_allowed_in_ms=…`。

## 云端通话事件被 Relay 拒绝时

内置 Agent 按顺序把来电、接通、挂断等通话状态提交给 Relay。某条事件提交失败时：

- Relay 返回 4xx（401、408、429 除外）表示它不会接受这条事件（通话已结束或过期、生命周期顺序不合法等），立即丢弃，继续处理后面的事件。
- 断网、超时、5xx、401、408、429 继续重试，但同一条事件最多占住队首 60 秒，之后丢弃，避免挡住后面的挂断和下一通电话。
- 被丢弃的是「挂断」时，仍会关闭同一通 Android 通话对应的云端媒体会话（按 Android 通话 ID 匹配，不会关掉另一通）。
- 云端会话只接受它自己那通 Android 电话的事件。外呼在执行拨号前开始记录新建 Telecom 通话，只绑定之后新增、号码匹配且唯一的通话；即使它在事件队列处理前已结束或移除，仍保留创建身份以正确清理会话。不能仅凭队列里的 `outgoing` 事件认领 ID。观察窗口为 15 秒，最多记录 64 通，超限或匹配有歧义时不猜测。呼叫等待中的第二通电话、或上一通电话迟到的事件不提交给 Relay，也不会结束当前通话。仍在缓存中的重复云端拨号命令返回缓存结果，不重新拨号或重建已结束的媒体会话；该缓存不跨进程重启持久化。
- 云端媒体握手遇到 401 时保留同一描述符和密钥，按既有退避重试，每个会话从第一次 401 起最多 60 秒，兼容 KV 部署的暂时不可见；成功握手重置窗口。期间交替出现断网或 5xx 不延长窗口。410 和其他 4xx（401、408、429 除外）立即停止。重试不新建 VoIP 推送；失败后 Android 电话仍在时保留会话位置，待该通电话结束后释放。此恢复不绕过鉴权，也不保证所有 KV 传播延迟都能在窗口内恢复。

自动化覆盖实际媒体管理器的旧事件隔离、独立通话归属、重复拨号缓存、丢弃挂断清理、401 重试/耗尽/成功重置。Standalone 测试同时构建 APK 并运行这些测试；并不代表真实来电、双向音频、弱网或各厂商系统已完成验收。本次仅合并代码，不随之部署 Relay 或发布 APK。

日志事件：`standalone_call_event_retry`、`standalone_call_event_dropped`、`standalone_call_event_drop_failed`、`standalone_call_event_other_call`、`standalone_cloud_call_closed_unconfirmed`、`standalone_cloud_media_abandoned`。重试、丢弃和放弃带异常类型、HTTP 状态和 Relay 返回的原因（只保留字母，不含号码等数字）；本地关闭和放弃还带 `call_uuid`，便于对上是哪一通云端通话。关闭被丢弃事件对应的通话时出错，只记 `standalone_call_event_drop_failed`，队列照常继续。

## 短信补收与提醒

- 普通权限和 Shizuku 分开保存收件箱进度。首次扫描或从没有扫描时间的版本升级时只追溯最近 15 分钟。之后按上次完整扫描的开始时间判断，预留 30 秒重叠。恢复备份时获得新 ID 的更早短信只推进游标。离线期间实际收到的短信可继续补收。
- 以 Android 收件时间 `received_at_ms` 判断是否需要提醒。旧版缺少该字段时回退到原短信 `timestamp`。收到超过 15 分钟的短信不再触发新的声音和横幅。此规则不改变短信在时间线中的原始时间。
- 重新配对前，旧版未绑定的云队列归入之前的接收设备。只向同一 `device_id` 补传，更新通知 token 不改变收件设备。已经在本地确认接收且超过提醒窗口的记录结束云端重试，保留去重信息。未确认的短信仍可在本地读取。
- 需要同时更新 Android、Relay 和 iOS 才能覆盖全部路径。可在调试日志中检查 `sms_inbox_scan` 的扫描与跳过数量，以及 `sms_notification_stale`。排查时无需提交号码、短信正文或验证码。

## 云端短信上传与重试

普通 Relay 已启用短信加密后，更换 Wi-Fi 或切到蜂窝网络不需要重新配对。若 iPhone 列表里能看到正文，通知却提示无法预览，请先更新两端并保留原配对。让 iPhone 和安卓网关恢复一次已认证的直连，刷新推送注册时会自动核对密钥。相同密钥不会重写，已失配的密钥只允许原接收设备通过加密通道同步。旧记录缺少归属信息时，安卓仅在存在唯一有效配对且接收端身份匹配时允许修复。密钥不会发送给 Relay。

扫码版先将加密短信交给自建收件箱。提交成功只代表中继已接收。iPhone 前台确认或通过所选的唤醒网关收到提醒是后续步骤。下文关于 APNs 回执和密钥的排查适用于自行运营推送的完整部署。

注册和心跳正常时，单条短信仍可能推送失败。新版在「状态」查看「云端短信」结果，点「云端 Relay → 诊断详情」查看连接信息。只要还有失败项，就优先显示待重试条数，其他短信成功不会清掉提示。

- Relay 返回 HTTP 202 和 `pushed: true` 时显示「APNs 已接受」。同一条重试后得到该回执时显示「重试成功」。这两种结果都不能证明 iPhone 已收到或解密。
- `duplicate: true` 表示 Relay 确认重复，本次没有新推送。旧版成功回包为空或没有明确回执时显示「推送结果未知」。无法解析的回包仍按原规则重试。
- 只有 Relay 明确返回 502 和 `APNs delivery failed` 时才提示推送失败。其他 502 也可能来自代理。完整 APNs 部署需核对推送密钥对当前 App 的授权、通知权限、APNs 环境和主题。更换 App 标识后重新建立云端配对。验证时让两端保持联网，断开局域网和蓝牙直连，再用新短信分别检查回执和手机上的实际显示。

内置 Agent 将短信提交给 Relay（`/v1/events/sms`），优先处理未失败的短信。队列不因断网时长主动丢弃，但本地最多保留 512 条，不能保证无限积压不丢失：

- 只有 Relay 返回 400 且正文精确匹配对应的 JSON 错误时，这条短信才标为 `cloud_rejected`，退出云端队列，同一轮继续提交后面的。明文只认 `invalid incoming SMS`，加密信封只认 `invalid encrypted SMS` 或 `encrypted SMS too large`。旧版 Relay 拒绝加密信封时返回的 `invalid incoming SMS` 和未知/代理 400 仍重试。未被本地确认的短信保留供本地读取，仍受存储容量限制。
- 其他任何失败（5xx、401、409「iPhone 尚无通知 token」、429、Cloudflare 的 403/404，以及断网、超时）都不放弃：本轮立即停止，整个队列按命令通道同一套冷却暂停（无响应 3 秒起、最长 60 秒；429/5xx 15 秒起、最长 300 秒；遵守 `Retry-After`，带抖动，任何一条成功即复位）。失败的那条自己再退避 5 秒起、翻倍、最长 5 分钟；暂停结束后先提交从未失败过的短信，所以一条坏短信不会把后面的饿死。
- 短信使用独立串行任务，每轮最多提交 10 条，不占用心跳或 HTTP 命令轮询线程。冷却从请求失败时开始计时，而非发送前。
- 关闭云端、切换设备身份或停止服务会取消短信请求；旧配置代际的回执不能继续处理后续短信或标记送达。未提交的纯本地功能集成时仍须保留进程级 Relay 出口门禁，不能用此配置校验替代它。
- 短信中心时间比本机快时，上传前改成本机当前时间（Relay 拒绝超前 5 分钟以上的时间）；去重编号不受影响。
- 短信提交失败不再让 Agent 主循环进入「正在重连」：心跳、命令拉取照常进行；401 仍会触发设备记录重新注册。重试状态只在内存里，App 重启后从头计时。

日志用 `standalone_sms_upload_retry`、`standalone_sms_upload_dropped` 和 `standalone_sms_upload_settled` 区分重试、拒绝和上传成功。只记录固定分类及可用的 HTTP 状态、尝试次数和暂停时间，不记录短信、标识符或回包内容。

## 运行架构

```text
iPhone / Apple Watch
        │  VoWLAN、VoBLE 或云端 Relay
        ▼
AirSIM Android Standalone APK
        ├─ 内置 Agent：身份、心跳、命令和媒体编排
        ├─ Telecom / SMS：运营商通话与短信
        └─ Shizuku UserService：通话 PCM 桥
```

Shizuku 仍是采集和注入系统通话音频所需的权限桥。Standalone 不能绕过 Android/OEM 的安全边界，也不能替代系统紧急呼叫能力。

启动时，在系统权限请求结束后检查 Shizuku：未安装显示官方下载安装地址（`https://shizuku.rikka.app/zh-hans/download/`）和「下载 Shizuku」按钮；已安装但未运行提供「打开 Shizuku」；已运行但未授权提供「授权」。已就绪不提示，每次启动最多提示一次，从下载页或 Shizuku 返回不重复弹窗；可选「稍后」继续进入 App，但未就绪的通话音频桥仍无法工作。不会静默下载安装或绕过系统授权。

## 构建与测试

兼容修复还包括：移除 `StringBuilder.isEmpty()`、URL 编解码的 `Charset` 重载与 `InputStream.nullInputStream()`；Android 10/11 通过旧版短信工厂保留所选短信 SIM，服务为空时有回退。Shizuku 静音改为 shell 身份的 `AudioManager` 能力检测、回读验证与原状态恢复，不依赖 OEM 可能未实现的 `cmd audio`；系统拒绝静音时明确失败，不能将静音能力或 JVM 测试当作真实双向通话验收。

共享测试与 APK 构建包含 Android 11/12 Java API 兼容性回归检查，防止日志读取、权限列表、VoWLAN 和 Relay 路径引用旧系统不存在的流读取及数组转换重载。该检查针对已知问题，不替代不同 Android 版本的真机启动和通话验收。

需要 JDK 17、Android SDK Platform 35、Build Tools 35 和 Python 3。构建脚本默认读取 `ANDROID_SDK_ROOT`；未设置时使用 Homebrew Android command-line tools 路径。

```sh
./android-standalone/test.sh
./android-standalone/build.sh
```

调试 APK 输出到：

```text
android-standalone/build/android/AirSIM-Android-Standalone-debug.apk
```

构建不可调试的正式签名 APK：

```sh
AIRSIM_ANDROID_BUILD_VARIANT=release \
AIRSIM_ANDROID_KEYSTORE=/absolute/path/to/airsim-android-release.jks \
AIRSIM_ANDROID_KEY_ALIAS=airsim \
AIRSIM_ANDROID_KEYSTORE_PASSWORD='从 Secret Store 注入' \
AIRSIM_ANDROID_KEY_PASSWORD='从 Secret Store 注入' \
./android-standalone/build.sh
```

正式 APK 输出为 `android-standalone/build/android/AirSIM-Android-Standalone-release.apk`。发布签名私钥和密码不得写入仓库、脚本、Release 或日志；覆盖升级时必须沿用上一版的签名证书。

## 安装与首次配置

1. 安装 APK，并启动 Shizuku；无线调试重启后通常需要重新启动 Shizuku。
2. 打开 AirSIM Standalone，授予电话、短信和通知权限，并按页面提示设为默认电话 App。可选择授权「读取短信」作为收件箱兜底。首次扫描范围见[短信补收与提醒](#短信补收与提醒)。拒绝时仍通过短信广播接收。部分安装来源可能因 Android 受限权限策略无法授予此权限。
   `读取手机状态/号码` 权限用于把 SIM 号码显示在 iPhone 的已配对 Agent 列表；运营商未写入本机号码或拒绝号码权限时，iPhone 会显示“号码未提供”。指定默认通话卡需要电话状态权限。
3. 小米 HyperOS 无法弹出默认电话选择页时，先在 Shizuku 中授权 AirSIM，再让 App 自动执行系统角色设置；无需手动运行 ADB 命令。
4. **Shizuku 13.6.0 在 HyperOS 3 上存在 PCM 启动回归**：PCM 子进程会反复启动即退出，必须使用 Shizuku 13.5.4 或等待上游修复。详见 [Shizuku 13.6.0 PCM 回归](../docs/shizuku-13.6.0-pcm-regression.md)。
5. 仅使用本地直连可跳过云端配置。扫码版按照[自建 Relay 与熄屏检查](#自建-relay-与熄屏检查)操作。完整 APNs 部署在 iPhone 保存 Relay 地址后同步，需核对主 App 标识和服务端推送配置。
6. iPhone 与 Android 在同一热点或局域网时优先验证 VoWLAN；随后再验证 Relay 远程模式。

### 默认通话卡（双卡 / 多卡）

在 Android AirSIM「设置 → 电话与短信 → 默认通话卡」中选择「跟随系统默认」或一张已启用的 SIM/eSIM。卡槽与运营商由系统提供；号码仅在已授权且运营商提供时显示。选项本地保存，重启或覆盖安装后保留。BLE、VoWLAN、Relay 和 Android 本机拨号均使用此设置，无需联网选卡。

AirSIM 使用系统 Telecom 的 `EXTRA_PHONE_ACCOUNT_HANDLE` 指定卡，不修改系统默认通话卡，也不修改默认短信卡。每次拨号重新检查账户；指定卡被停用、移除或电话状态权限被撤销时，明确报错，不自动改用其他卡。紧急呼叫仍由系统的安全路由决定，不保证使用此选项。

### 测试虚拟免提的兼容上行

Android 13 及以上的 Standalone 支持尝试虚拟免提。「兼容上行（实验）」默认关闭，目前仅在真我 GT5 Pro（RMX3888）和调试版三星 SM-F766U 上提供。Android 12 的 Redmi 9 仍使用原 PCM 音频桥。

1. 先在原设置下测试一通远端电话。挂断后，进入「设置 → 音频与权限 → 音频兼容性」，先打开「虚拟免提」，再打开「兼容上行（实验）」。
2. 再次接通远端电话后，系统重定向负责接收声音，普通电话通道负责发送声音。此时会尝试静音安卓本机。请分别确认双方能听到对方、安卓本机是否仍出声，以及挂断后本机声音是否恢复。
3. 在「状态 → Agent 自动检测」查看上一通的 N4（实际音频路径或回退）和 N8（上行写入与路由）。即使写入成功，仍需对方确认实际可听。出现单向无声时，挂断后关闭兼容上行。关闭虚拟免提也会清除此选项。

### 配置 VoBLE 蓝牙模式

设备名与号码在认证后的 `device_info` 命令、VoWLAN 健康检查和 Standalone Relay 心跳中实时读取。号码对应当前默认通话卡；换卡、停用卡或号码不可读时不回填首次配对保存的旧号。iPhone 新版设置页可删除某一配对设备的本机记录；在线蓝牙删除会尝试撤销双方凭据，离线删除后若 Android 仍保存旧认证，可在本 APK 的「VoBLE 认证配置」中清除后重新配对。

VoBLE 是设置中的独立模式，不要求先建立 VoWLAN，也不会改变已有 VoWLAN/Relay 配置：

1. Android 保持 AirSIM Standalone 为默认电话 App，授予附近设备/蓝牙与通知权限，并确认 Shizuku PCM 音频桥显示运行中。
2. 在 Android 状态页启用 VoBLE；在 iPhone AirSIM 设置中选择“蓝牙直连”，扫描并选择目标 Android。
3. 两端核对同一个短码后确认配对。长期密钥仅保存在 Android Keystore 和 iOS Keychain，不应截图、记录或写入日志。
4. 配对完成后先做一通拨出和一通呼入，分别检查接听、拒接、挂断、静音、扬声器和 DTMF，再检查双向音频。

蓝牙模式通过 BLE GATT 传送控制与 G.711 μ-law 8 kHz 单声道音频，帧使用 AES-256-GCM 认证加密。它不使用 Relay、PushKit 或云端注册参数，也不提供 Bluetooth PAN 网络共享；iPhone 的互联网连接需要单独配置。Android PCM 桥、默认电话角色和系统 Telecom 仍是必需条件。三秒内的短暂断链只恢复同一 `call_id`/generation，超过三秒会结束本次媒体会话，防止旧包进入下一通电话。

VoBLE 拨号时，iPhone 创建的临时 `call_id` 与 Android Telecom 随后发布的权威 `call_id` 属于同一个 generation；Android 只替换 ID，不推进 generation。这样媒体启动、DTMF 与挂断不会被误判为上一通电话的 `call_mismatch`。

设置页的“VoBLE 认证配置”会显示蓝牙权限、凭据与当前会话状态。正常取消配对由 iPhone 通过已认证控制通道发起，并同时删除两端凭据；若一端重装后出现 `already paired`、`peer is not paired` 或重连认证失败，可在 Android 该页面本地清除旧凭据，再在 iPhone 清除本机旧凭据并重新核对六位安全码。清除操作不会修改 VoWLAN 或 Relay 配置。

iOS 被用户强制退出后不保证后台 BLE 来电唤醒；重新打开 AirSIM 后会恢复扫描。Apple Watch 由 iPhone 的 CallKit/WatchConnectivity 镜像来电与控制状态，不直接连接 Android BLE，音频能否切到手表取决于 iPhone/watchOS 的系统路由。

锁屏来电使用独立的高优先级「AirSIM 来电」通知渠道；Android 14 及以上若系统关闭了该 App 的全屏来电权限，可能只显示可操作的横幅通知。此权限由系统/用户控制，App 不能绕过。请在目标设备上分别实测锁屏接听、拒接、挂断以及 iPhone 端音频路径。

### 闪退报告

Standalone 和 AVF Bridge 都会在 App 进程发生未处理异常时，将最近一次 Java 堆栈保存到应用私有目录。报告包含 App 版本、Android SDK、设备型号、线程和异常堆栈，并在写入和分享前脱敏电话号码、令牌、密码与配对码；最多保留一份，报告上限为 48 KiB。

下次打开 App 时会提示“检测到上次闪退”。用户可选择发送、进入“调试”页查看发送入口，或稍后处理。“发送闪退报告”使用 Android 系统分享面板，并附带最多 12 KiB 的最近脱敏 Debug 日志；App 不会自动上传。调试页可单独删除闪退报告，清除后无法恢复。

无线调试安装示例：

```sh
adb connect DEVICE_IP:WIRELESS_ADB_PORT
adb install -r android-standalone/build/android/AirSIM-Android-Standalone-debug.apk
```

无线调试地址与端口每次配对都可能变化，示例值不能当作固定设备配置。

## 从 AVF 版迁移

- Standalone 使用独立包名，不会自动读取旧 AVF 版 App 的本地数据；迁移前记录 Relay、设备 ID 和配对资料。
- 安装并验证 Standalone 后，将它设为默认电话 App；不要让两个 AirSIM 包同时控制同一通话。
- Standalone 正常工作后即可停止 AVF Agent。删除 Debian/AVF 数据属于独立的破坏性操作，不是 APK 安装流程的一部分。
- 需要回退时，重新把旧 App 设为默认电话 App，并恢复对应的 AVF Agent；两个版本可保留在设备上用于回退。

## 真机验收

- 页面显示内置 Agent、Relay 和 VoWLAN 状态正常，且不依赖 `8575/8576`；
- Android 重启后前台服务能恢复，Shizuku 失效时页面给出明确提示；
- iPhone 可拨号、接听、拒接、挂断和发送 DTMF；
- Android 与 iPhone 双向通话音频都从预期设备输出，没有回到小米本机听筒；
- 短信发送结果以 Android 系统回执为准，并由收件方确认实际收到；
- 让同一发件人分别向两张卡发送相同内容，检查 iPhone 保留两条记录并标明各自的接收卡。分别用两张卡回复，核对收件方看到的实际发件号码；
- 分别测试同网 VoWLAN 与异网 Relay，通话中不切换传输路径。
- 单独选择 VoBLE 后关闭 Wi-Fi，确认拨出、呼入和双向音频不访问 Relay；再验证三秒内同通话恢复和超时终止。

完整项目级结果、未连接设备和失败场景记录在 [VoBLE 真机测试矩阵](../docs/voble-real-device-test-matrix.md)。

## 未发布：VoBLE 广播恢复（2026-10-19）

蓝牙在服务启动时关闭、之后才打开，旧实现不会自动恢复 GATT 广播，只能等下一次 `startService`；广播 `onStartFailure` 也会永久关闭 server。现在 `VoBLEGatewayService` 监听 `BluetoothAdapter.ACTION_STATE_CHANGED`：`STATE_ON` 重新 `gatt.start()`，`STATE_OFF` 关闭失效 server。广播失败仍先关闭失效 server，再由服务按 2/4/8 秒有界重试 3 次，成功或服务重启重置；超过次数记录 `voble_gatt_advertising_gave_up`。日志新增 `voble_bluetooth_on_restart_advertising`、`voble_gatt_advertising_retry_scheduled` 与 `voble_gatt_advertising_confirmed`，不含设备名、地址或密钥。JVM GATT 生命周期回归通过；正式 APK 需用原 release keystore 重新构建，本轮未安装，不能用 debug 包覆盖或先卸载（会清配对数据）。

## 安全边界

- 通话 PCM 只在内存与网络中处理，不落盘；
- 日志不得包含完整短信、电话号码、Push token、配对密钥或 Relay 密钥；
- APK 不包含 APNs 私钥、Cloudflare token、Android 发布私钥或 Apple 签名身份；
- 本项目仅限 [PolyForm Noncommercial License 1.0.0](../LICENSE) 允许的非商业用途。
## 未发布：PCM 探活与空闲日志修复（2026-10-19）

空闲时 `pcm_health ... bridge_listening pcm_initialized=false` 是桥等待通话的正常状态。此前 `VoWLANGatewayService.portOpen()` 的 TCP 探活会让桥先创建 AudioRecord/AudioTrack 再读握手，探活关闭后产生 `session_error/handshake_failed`，并可能短暂占用音频。现在桥先校验 `AIRSIMPCM1` hello 再建端点；纯探活以 `ProbeClosed` 静默关闭。空闲 health 日志降为状态变化/30s 心跳，通话中保持每秒并带 `in_call`。桥单测 65 项、Android JVM 通过。注意同 versionCode 覆盖安装可能复用旧 Shizuku daemon，正式升级应递增 versionCode。

## 未发布：多 SIM 卡槽选择（2026-10-19）

配对 iPhone 可在拨号页选择**本次通话**使用的 SIM/PhoneAccount：BLE `device_info` 与 VoWLAN `/v1/health` 新增 `sim_slots`（id/label/number/default），BLE `dial` 与 VoWLAN `/api/calls/dial` 接受 `sim_account`。安卓通过 `DefaultCallAccount.dialExtras(context, simAccount)` 只覆盖本次 `placeCall`，不修改 App 的全局默认通话卡；卡槽 ID 只用于匹配 Telecom handle，号码不写入日志。只有多于一个 call-capable 账号时 iPhone 才显示选择按钮。当前三星仅一个 SIM 账号，真机未显示该按钮；AVF Go Agent 与 Cloud Relay 命令尚未透传 `sim_account`，会回退默认卡。

## Relay 命令路由

多台安卓按 Agent 定向收取云端命令。连接稳定后重置退避，WSS 与 HTTP 补漏共用冷却时间。见[协议与升级顺序](../docs/relay-agent-routing.md)。
