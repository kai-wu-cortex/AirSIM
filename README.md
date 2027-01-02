# AirSIM — Android 与 iPhone / Apple Watch 跨设备通话、短信和 VoWLAN

[Apps v0.9.14 · Android 163 / iOS 222](docs/releases/0.9.14.md) 改进换网后的短信预览、安卓短信发送回执、Duo 导航与普通和自建 Relay 的切换。AVF Linux Agent 保持 v0.4.7。

**扫码配置**　[自建 Relay 快速开始](push-relay-worker/self-hosted/PRIVATE-RELAY.md) · [iPhone 扫码与唤醒](iOS/README.md#自建-relay-与官方唤醒) · [安卓连接诊断](android-standalone/README.md#自建-relay-与熄屏检查)

自建 Relay 请使用 [v0.9.14 源码](https://github.com/kai-wu-cortex/AirSIM/tree/v0.9.14/push-relay-worker/self-hosted)，配合本版 iPhone 和 Android Standalone。官方唤醒可选，由签名方维护。只使用局域网时无需部署服务器。

[![Android Standalone](https://img.shields.io/badge/Android-Standalone%20APK-3DDC84?logo=android&logoColor=white)](android-standalone/README.md)
[![iOS](https://img.shields.io/badge/iOS-16.3%2B-000000?logo=apple&logoColor=white)](iOS/README.md)
[![watchOS](https://img.shields.io/badge/watchOS-10%2B-000000?logo=apple&logoColor=white)](iOS/README.md)
[![Android AVF](https://img.shields.io/badge/Android%20AVF-Linux%20arm64-FCC624?logo=linux&logoColor=black)](module/packaging/README.md)
[![Apps release](https://img.shields.io/badge/Apps-v0.9.14-2563EB)](https://github.com/kai-wu-cortex/AirSIM/releases/tag/v0.9.14)
[![AVF Agent release](https://img.shields.io/badge/AVF%20Agent-v0.4.7-0F766E)](https://github.com/kai-wu-cortex/AirSIM/releases/tag/v0.4.7)
[![Cloudflare Relay](https://img.shields.io/badge/Relay-airsim--push.remotepilot.site-F38020?logo=cloudflare&logoColor=white)](https://airsim-push.remotepilot.site/healthz)
[![Project status](https://img.shields.io/badge/status-active%20development-1f6feb)](#项目状态)
[![License](https://img.shields.io/badge/license-PolyForm%20Noncommercial%201.0.0-7c3aed)](LICENSE)
[![GitHub stars](https://img.shields.io/github/stars/kai-wu-cortex/AirSIM?style=flat&logo=github&label=Stars)](https://github.com/kai-wu-cortex/AirSIM/stargazers)

**AirSIM 让 iPhone 和 Apple Watch 使用安卓手机上的 SIM 卡打电话、收发短信。** 推荐安装 Android Standalone。安卓负责蜂窝通话、短信和音频桥，iPhone 可以通过局域网、蓝牙或公网 Relay 连接。新版安卓首页可查看连接和来电提醒，调试页按 N1–N9 展示通话过程。

## 选择连接方式

| 使用场景 | 从哪里开始 | 需要准备 |
| --- | --- | --- |
| 两台手机在附近 | [VoWLAN 靠近配对](docs/nearby-pairing.md) 或 [VoBLE 蓝牙直连](#voble-蓝牙模式) | 两端配对。VoWLAN 还需要可互访的局域网或热点 |
| 远程通话、收发短信，先用 iPhone 前台 | [Docker 自建 Relay](push-relay-worker/self-hosted/PRIVATE-RELAY.md) | 一台服务器和 HTTPS 入口。前台模式无需 Apple 服务端密钥或 Cloudflare 账号 |
| 自建 Relay 还要锁屏提醒 | [可选官方唤醒](push-relay-worker/wake-gateway/README.md) | 客户端签名方提供匹配的网关，用户在 iPhone 手动开启 |
| 自己运营 APNs、Dashboard 和完整服务 | [ECS 完整版](push-relay-worker/self-hosted/README.md) 或 [Cloudflare Worker](push-relay-worker/README.md) | 自己的 Apple 推送凭据、独立的部署资源和域名或 HTTPS 入口 |
| NAS 只转发到某台安卓 | [自建域名 TLS 直连](docs/self-hosted-tls-direct.md) | 现有 VoWLAN 网关和可信 TLS 入口，沿用直连配对流程 |

AirSIM is a source-available, noncommercial project for calls and messages across Android phones, iPhone and Apple Watch. It supports local connections and cloud relays, including a self-hosted Docker option for Android Standalone and iPhone.

> 本仓库不提供 Apple 签名身份、生产密钥或云平台账号。维护者的 Relay 仅适用于匹配的签名构建。自行签名时请核对主 App 的 Bundle ID，按上表选择服务。紧急呼叫请使用系统电话。

> [!IMPORTANT]
> 本项目面向个人学习、研究、实验和其他非商业用途。任何商业使用、收费服务、商业产品集成或预期商业应用均未获授权；如需商业许可，必须事先取得版权所有者的单独书面许可。详见 [PolyForm Noncommercial License 1.0.0](LICENSE)。由于禁止商业用途，本项目属于 **source-available**，不是 OSI 定义的开源软件。

**Tags / Topics:** `Android` · `iPhone` · `Apple Watch` · `CallKit` · `PushKit` · `VoWLAN` · `VoBLE` · `Android AVF` · `Docker` · `Cloudflare Workers` · `APNs` · `SwiftUI` · `Go`

## 讨论群 ##
<img width="362" height="358" alt="image" src="https://github.com/user-attachments/assets/402158bb-2263-408c-a85f-00b34a16b1bd" />
https://t.me/+TRDazm-qnXlhNGRl

## 0.9.14 使用指南

| 想做什么 | 操作方法 |
| --- | --- |
| 查看 iPhone 新功能 | 点开条目查看用法。可在「设置 → 支持 → 关于 AirSIM → 当前版本更新内容」重看，或在「支持 → 赞助 AirSIM」查看自愿赞助方式。[新功能页与赞助](docs/app-updates.md#iphone-新功能页与赞助) |
| 自建 Relay 并扫码配置 | 在 iPhone「设置 → 设备 → 云端 Relay」打开「使用自建 Relay」，点「复制提示词」，粘贴给能操作服务器的 AI。部署后在「服务器配置」扫码，同网同步安卓。[纯文本提示词](push-relay-worker/self-hosted/DEPLOY-PROMPT.txt) · [操作指南](push-relay-worker/self-hosted/PRIVATE-RELAY.md) |
| 查看安卓通话进度 | 在「状态」点「通话诊断」，或进「调试」对照当前通话与上一通，查看 N1–N9 节点并导出日志。[检测说明](docs/android-agent-audio-detection.md) |
| 快速配对 | 两端升级到 0.9.14，连接同一 Wi-Fi 或让 iPhone 加入安卓热点。安卓打开「一次性配对」，iPhone 进入「设置 → 连接与设备 → 添加设备 → 自动发现配对」。选择相同的临时编号，核对两端的六位数字后分别确认。[靠近配对步骤](docs/nearby-pairing.md) |
| 排查发现失败 | 允许 iPhone 访问本地网络，检查热点或路由器是否开启客户端隔离。蓝牙只辅助发现，VoWLAN 仍需要可达的局域网。也可使用[手动地址配对](docs/manual-ip-pairing.md)。 |
| 分清哪台手机、哪张卡收到短信 | 同一发件人的短信按设备和线路区分。优先匹配本机号码，缺失时再使用订阅标识或卡槽。回复时无法唯一确认原卡，可点「选择回复线路」手动指定。[iPhone 操作说明](iOS/README.md#当前源码中的-iphone-功能) |
| 区分同型号设备 | 在「设置 → 连接与设备」中为每台手机设置本地名称。设置、拨号和灵动岛共用厂商图标，切换设备后，灵动岛跟随当前选择。[图标与状态](docs/live-activity-status-reconciliation.md) |

iPhone 暗色模式使用纯黑背景。「最近」与「短信」切换时只有顶部按钮过渡，批量操作位于选择模式底部。

## 核心能力

- **应用版本说明与更新检测**：iOS／Android 首次安装或升级后展示离线说明，设置中可重看／手动检查应用新版；前台每日最多自动检查一次，不自动下载安装，不与 Linux Agent 更新混用。[说明](docs/app-updates.md)。

- **跨设备电话**：在 iPhone 或 Apple Watch 上拨号、接听、拒接、挂断、静音并发送 DTMF，由 Android 手机完成运营商通话。
- **安卓来电提醒**　在 Standalone 首页选择「iPhone 优先」或「两端提醒」。安卓的实际响铃、静音和全屏显示受默认电话角色、通知权限及厂商系统影响。
- **跨设备短信**　安卓负责实际收发。自建模式在 iPhone 前台收取，并可补收离线短信。官方唤醒或完整 APNs 部署可提供系统提醒。
- **小米短信辅助**：MIUI 非默认短信 App 无法读取完整 inbox 时，使用无障碍辅助确认“是否发送短信”，并可选择只转发 `com.android.mms` 新短信通知来回信；不要求默认短信角色，也不能绕过系统签名限制。
- **VoBLE 蓝牙直连**：独立于 Wi-Fi、Relay、PushKit 的连接模式，通过认证 BLE GATT 承载电话控制与双向音频；控制消息支持分片，选中会话断线后按 1/2/4/8/16 秒退避自动重连。
- **VoWLAN 本地直连与恢复**：同一局域网或 Android 热点内使用 HMAC 认证的控制与 PCM 链路；网络恢复时重新发现并认证，通话中不切换传输。
- **自建域名直连（试验性）**：支持 HTTPS 域名首次加密配对；已配对设备也可添加 NAS／软路由的 HTTPS 控制与 TLS 音频入口。局域网优先，需主动配置，兼容现有安卓 VoWLAN 协议。[配置与边界](docs/self-hosted-tls-direct.md)。
- **手动地址配对**：自动发现受限时可填写 Android IPv4 与配对端口，保留六位码加密认证；支持局域网及 Tailscale 地址。
- **CallKit、PushKit 与 Live Activity**：iPhone 使用系统来电界面和 VoIP push；灵动岛/锁屏可切换 Android Agent，并显示通话与连接状态。
- **单 APK Android 端**：内置 Agent 与 Bridge，安装后不再依赖 AVF Linux、Terminal、Debian 或 installer。
- **云端 Relay**　扫码版在自己的服务器中转通话音频、指令和短信事件，官方唤醒独立可选。完整版可部署在 Cloudflare 或 ECS。
- **连接状态与自检**　iPhone 和安卓分别显示设备心跳、控制连接和通话媒体。当前 Relay 按所选安卓最近 150 秒内的心跳判断在线，通话是否双向有声需单独验证。
- **HyperOS 自动配置**：默认电话角色界面不可用时，可通过已授权 Shizuku 让 APK 自动完成系统角色设置。
- **Android 通话音频桥**：通过 Shizuku `UserService` 和系统 `TYPE_TELEPHONY` 路由在内存中转发双向 PCM，不保存通话音频。

## 系统架构

Android Standalone 内置 Agent、Telecom、短信和 PCM 音频桥。以下是扫码版的两条路径。每通电话在建立时选定传输方式，通话中不自动改道。

```text
Android Standalone  ←────→  自建 Relay  ←────→  iPhone 前台
                                │
                         可选的加密唤醒事件
                                ↓
                           官方唤醒网关  ──→  APNs  ──→  iPhone 锁屏提醒
```

扫码版目前面向 iPhone 和 Android Standalone。Apple Watch 独立推送、远程启动 Live Activity 和旧 AVF Linux Agent 沿用各自的兼容说明。

### VoBLE 蓝牙模式

VoBLE 是与 VoWLAN、云端 Relay 并列的模式选项，不是现有 Wi-Fi 链路的必需组件。选择“蓝牙直连”后，iPhone 与 Android 使用一次性短码确认的临时密钥完成配对，控制消息和 G.711 μ-law 8 kHz 单声道音频均使用 AES-256-GCM 认证加密；通话期间绑定同一个 `call_id` 和 generation，避免重连后误操作另一通电话。短暂断链只允许在三秒内、同一通电话和同一 generation 上恢复。

蓝牙模式只传送 AirSIM 控制与通话音频，**不会把 Android 的移动网络通过 Bluetooth PAN 共享给 iPhone**。需要上网时仍应单独使用 Android 热点、Wi-Fi 或 iPhone 自身蜂窝网络。iOS 端继续使用 CallKit 展示和管理通话，但本地蓝牙模式不需要 PushKit 或 Relay；App 被用户强制退出后，iOS 不保证 BLE 后台唤醒，来电前应重新打开 AirSIM。Apple Watch 可镜像 iPhone 的 CallKit 来电和控制状态，实际音频路由仍由 iPhone/watchOS 系统决定，并不是 Watch 直接连接 Android BLE。

实现与验收边界见 [VoBLE 设计](docs/superpowers/specs/2026-10-12-voble-bluetooth-call-design.md) 和 [VoBLE 真机测试矩阵](docs/voble-real-device-test-matrix.md)。

## 仓库结构

| 目录 | 组件 | 主要职责 |
| --- | --- | --- |
| [`android-standalone`](android-standalone/README.md) | Android Standalone APK | 推荐入口；把 Agent、Telecom、短信、VoWLAN、Relay 和媒体编排合并为单一 APK |
| [`android/phone-control-app`](android/phone-control-app/README.md) | Android 控制 App | 默认电话角色、Android Telecom、配对、短信、VoWLAN 与守护服务 |
| [`android/phone-audio-bridge`](android/phone-audio-bridge/README.md) | 三星通话音频桥 | 通过 Shizuku 提供双向 PCM，并限制在 AVF 私网接口 |
| [`module/module-agent`](module/module-agent/README.md) | Android AVF Agent | 控制 API、设备状态、Relay 心跳、命令与媒体编排 |
| [`module/avf-installerd`](module/avf-installerd) | AVF 救援安装服务 | 校验签名 Debian 包、健康检查与失败回滚 |
| [`module/packaging`](module/packaging/README.md) | AVF Debian 发布 | 构建单一 `arm64` 包、systemd 单元和首次安装脚本 |
| [`iOS`](iOS/README.md) | iPhone / Apple Watch App | CallKit、PushKit、VoWLAN、短信、实时活动与通话媒体 |
| [`push-relay-worker`](push-relay-worker/README.md) | Relay 核心 | 设备注册、命令路由、媒体及完整 APNs 模式 |
| [`self-hosted`](push-relay-worker/self-hosted/PRIVATE-RELAY.md) | Docker 自建 | HTTPS、扫码邀请、持久化和前台收件箱 |
| [`wake-gateway`](push-relay-worker/wake-gateway/README.md) | 可选唤醒 | 由签名方独立部署，验证授权并向 APNs 提交提醒 |
| [`docs`](docs) | 协议与设计文档 | VoWLAN / VoBLE 设计、三星热点配对协议与安全边界 |

## 快速开始

### 当前发布基线

| 组件 | 当前版本或地址 |
| --- | --- |
| Android Standalone / AVF Bridge | [`v0.9.14 (163)`](https://github.com/kai-wu-cortex/AirSIM/releases/tag/v0.9.14)，推荐安装 Standalone |
| iPhone / Apple Watch App | `0.9.14 (222)`，随 [v0.9.14](https://github.com/kai-wu-cortex/AirSIM/releases/tag/v0.9.14) 提供 full／sideload unsigned IPA；TestFlight 通过 Apple 单独分发 |
| Android AVF Linux Agent | [`v0.4.7`](https://github.com/kai-wu-cortex/AirSIM/releases/tag/v0.4.7)（Debian 包版本 `0.4.7-1`） |
| AirSIM Relay | `0.2.1` · [`https://airsim-push.remotepilot.site`](https://airsim-push.remotepilot.site/healthz) |
| DJOneHub Relay | `https://push.remotepilot.site`（独立服务，AirSIM 不得使用） |

### 应用发布包

[Apps v0.9.14 · Android 163 / iOS 222](docs/releases/0.9.14.md) 改进换网后的短信预览、安卓短信发送回执、Duo 导航与普通和自建 Relay 的切换。AVF Linux Agent 保持 v0.4.7。

- `AirSIM-Android-Standalone-0.9.14.apk`：推荐新安装，内置 Agent，不依赖 AVF Linux。
- `AirSIM-Android-AVF-0.9.14.apk`：旧 AVF 部署的 Android Bridge；不包含新的 Linux Agent。
- `AirSIM-iOS-0.9.14-build222-unsigned.ipa`／`-sideload-unsigned.ipa`：公开未签名包，必须用部署者自己的 Team、Bundle ID 与 profiles 重签，不能直接安装或上传 TestFlight。
- TestFlight：本版使用 production APNs 的 build 222，可用状态以 TestFlight 中的测试群组和 Apple 审核结果为准。

正式 APK 使用既有 AirSIM Release 证书，可覆盖同包名、同签名安装；不要先卸载或清除配对数据。历史版本与旧 Android 10–13 修复包仍保留在 [Releases](https://github.com/kai-wu-cortex/AirSIM/releases)。Debug 包与正式包签名不同，不能直接覆盖。

### 1. 准备开发环境

- Android 测试手机，支持 Android Telecom、Shizuku 和无线调试；Standalone 不要求 Android AVF Linux 环境。
- Android 构建：JDK 17、Android SDK Platform 35 与 Build Tools 35。
- Apple 构建：Xcode；工程最低目标为 iOS 16.3 和 watchOS 10。
- Agent 构建：Go 1.24。
- 自建 Relay 使用 Docker Engine 和带 `--wait` 的 Docker Compose。运行仓库的 Relay 测试需 Node.js 22.13 或以上。Cloudflare 完整部署另需 Wrangler。

### 2. 构建 Android Standalone APK

```sh
./android-standalone/test.sh
./android-standalone/build.sh
```

安装 APK 后，将 AirSIM Standalone 设为默认电话 App，启动 Shizuku 并向 AirSIM 授权。小米 HyperOS 无法显示系统角色选择页时，App 会在 Shizuku 授权后自动设置。完整步骤见 [Android Standalone 文档](android-standalone/README.md)。

### 3. 可选：安装旧 Android AVF Agent

新设备请优先使用上一节的 Standalone APK。只有需要兼容旧部署或回退时，才使用以下 AVF 流程。

首次安装时进入 Android AVF Linux Terminal，确认 Debian 提示符可用后执行（`pipefail` 会让下载失败明确报错）。已有 `0.4.4-1` 的设备不能用首次安装命令升级，应使用下一段的一次性密钥迁移命令：

```sh
bash -o pipefail -c 'curl -fsSL --connect-timeout 10 --max-time 90 --retry 2 --proto =https --proto-redir =https --tlsv1.2 https://github.com/kai-wu-cortex/AirSIM/releases/download/v0.4.7/install-avf.sh | sudo sh'
```

已安装 `0.4.4-1` 的设备必须在同一个 AVF Terminal 中执行一次签名密钥迁移；脚本先核对旧包摘要、验签新包、保留旧包，失败时尝试回滚。**不要在 App 中直接点“更新到最新版”：旧 installer 尚不信任新公钥。**

```sh
curl -fsSL --connect-timeout 10 --max-time 90 --retry 2 --proto =https --proto-redir =https --tlsv1.2 -o /tmp/airsim-rotate-v0.4.5.sh https://github.com/kai-wu-cortex/AirSIM/releases/download/v0.4.5/rotate-avf-key.sh
printf '%s  %s\n' '9ae6b8c69d5d9877638a50240282a67d06b73d807dba444c816c5efb9c5ec04d' /tmp/airsim-rotate-v0.4.5.sh | sha256sum -c - && sudo sh /tmp/airsim-rotate-v0.4.5.sh
```

App 仅复制命令，必须在 Debian Terminal 中粘贴执行。安装器只接受匹配的 `arm64` Debian 包和 Ed25519 签名。**只有 Agent 与 installerd 健康检查均通过才算安装完成。**修复版引导脚本遇到已有 `current.deb` 时优先恢复服务，必要时从保留包重装，不再把“已安装”变成无法修复的死路。随后在 Terminal 运行 `sudo airsim-avf-pair`，把控制 token 保存到 Android App；AVF 地址取当前设备动态分配的来宾私网地址，不能照抄示例网段。后续更新、修复和回滚由独立的 `airsim-installerd` 完成。若 App 显示“尚未配对”或 `8576` 不可用，见 [AVF 安装与无损排障指南](docs/AVF_INSTALL_GUIDE.md)；包细节见 [AVF Debian 发布文档](module/packaging/README.md)。仓库源码的修复须重新签名并发布 GitHub Release，才会进入上述在线安装命令。

如果 `apt` 报 `udev` 与 `libudev1` 版本不一致，先按安装指南模拟系统依赖修复，不要直接运行可能删除系统组件的 `apt --fix-broken install`。修复版引导脚本会在安装 Agent 前拦截已有的 Debian 依赖故障。

同一 AVF 内可以保留 DJOneHub：AirSIM 专用 Agent / installer 端口为 `8575` / `8576`，不占用 DJOneHub 的 `7575`。安装前核对 GitHub Release 已包含这次端口迁移；旧版在线安装包仍会监听 `7575`，**不要在 DJOneHub 并存环境运行旧版命令**。

0.4.5 的修复、密钥迁移和验收步骤见 [Release Markdown](docs/releases/0.4.5.md)。

### 4. 配置并签名 iPhone / Apple Watch App

```sh
open iOS/AirSIM.xcodeproj
```

使用自己的 Apple Developer Team，为主 App、Watch App、Live Activity Extension 和 Notification Service Extension 设置唯一 Bundle ID，并重新生成 provisioning profile。Xcode 工程中的 `com.example.airsim` 只是占位符，不能直接用于发布或 APNs。签名、CallKit、PushKit 与 APNs topic 的对应关系见 [iOS / watchOS 文档](iOS/README.md)。

### 5. 可选的云端连接

**先选中继**　开发版在 iPhone「设置 → 设备 → 云端 Relay」提供「使用自建 Relay」开关。首次使用默认关闭，沿用普通 Relay 和原有推送。打开后可扫码或粘贴配置，确认前继续使用原服务。已启用的自建配置在升级后保持开启。旧版没有开关时，直接进入「服务器配置」。

**用 AI 部署扫码版**　在 iPhone「设置 → 设备 → 云端 Relay → 使用自建 Relay → AI 一键部署自建 Relay」点「复制提示词」。把全文粘贴给已有服务器操作权限的 AI，等它检查并部署，再在自己的终端查看二维码。可选填域名或固定公网 IPv4，留空时由 AI 确认地址。默认不启用官方唤醒。

[直接复制默认提示词](push-relay-worker/self-hosted/DEPLOY-PROMPT.txt)适用于主 App 标识 `com.eric3u.airsim`。自签用户优先从 App 复制，自动带入实际标识。不要向 AI 发送登录密码、私钥或二维码。

**手动部署扫码版**　准备好`v0.9.14` 的源码、Docker 和一个解析到服务器的域名。下例适用于公网 TCP 80、443 空闲的服务器。请替换域名，并将 `ALLOWED_BUNDLE_ID` 改成 iPhone 主 App 的实际标识。

```sh
cd push-relay-worker/self-hosted
ALLOWED_BUNDLE_ID=org.example.airsim ./start.sh relay.example.com
./start.sh status
```

在可信终端查看启动时生成的二维码，或执行 `./start.sh pair` 取得新码。5 分钟内在 iPhone「设置 → 设备 → 云端 Relay → 使用自建 Relay → 服务器配置」扫码，确认地址。在同一 Wi-Fi 同步已配对的安卓，或选择稍后添加设备。先测试前台收信和通话，再按需开启唤醒。

**两项自检**　在「云端连接自检」分别查看中继和官方唤醒网关的地址与检查结果。HTTPS 地址省略默认端口，仅在使用其他端口时显示端口号。用户只需部署自己的中继。官方唤醒由开发者维护，与官方普通 Relay 共用正式版默认入口 `https://airsim-push.remotepilot.site`。先检查网关是否可用，也可在「服务器配置 → 编辑唤醒网关」手动指定兼容网关。确认它与自建 Relay 的 `WAKE_GATEWAY_URL` 相同后再开启唤醒。Apple 私钥只放在网关侧。详见[唤醒与验收](push-relay-worker/self-hosted/PRIVATE-RELAY.md#3-选择是否需要官方唤醒)。

已有反向代理、只有公网 IPv4、需要切换或恢复原服务器时，见[自建 Relay 操作指南](push-relay-worker/self-hosted/PRIVATE-RELAY.md)。不要将一次性配置链接发给 AI 助手。

**完整 APNs 版**　按 [Cloudflare Worker](push-relay-worker/README.md) 或 [ECS](push-relay-worker/self-hosted/README.md) 的手册配置 Apple 凭据和独立存储。在 iPhone 选择「保存 Relay 地址」。如果正在使用扫码版，请先关闭「使用自建 Relay」，确认「切回普通 Relay」。

## Apple 自有签名要求

AirSIM 不附带原作者的 Apple Developer Team、App ID、证书或 provisioning profile。每位使用者必须：

1. 将主 App 的 `com.example.airsim` 替换为自己控制的唯一 Bundle ID。
2. 将 Watch App、Live Activity Extension 和 Notification Service Extension 分别设置为主 Bundle ID 加 `.watchkitapp`、`.liveactivity` 与 `.notificationservice`。主 App 与 Notification Service Extension 需开启 Keychain Sharing，共用 `$(AppIdentifierPrefix)airsim.e2e-sms`，用于端到端加密云端短信（[iOS 文档](iOS/README.md)）。
3. 使用自己的 Apple Developer Team、开发/分发证书与 provisioning profile 重新签名。
4. 在 Relay 中把 `ALLOWED_BUNDLE_ID` 设置为同一个主 App Bundle ID。
5. 使用推送时核对构建和服务端的 APNs 环境。扫码版的可选唤醒只覆盖 iPhone。完整 APNs 版分别验证 PushKit、短信、Watch 和 Live Activity。

只替换签名证书而保留他人的 Bundle ID，不能获得对应 App ID 或 APNs topic 的权限。

## 文档导航

| 文档 | 适用场景 |
| --- | --- |
| [Android Standalone APK](android-standalone/README.md) | 推荐安装、构建、签名、HyperOS 权限、迁移与真机验收 |
| [旧 Android 控制 App](android/phone-control-app/README.md) | AVF 兼容模式、默认电话角色、配对与厂商兼容性 |
| [三星通话音频桥](android/phone-audio-bridge/README.md) | Shizuku 音频桥构建、运行和 PCM 边界 |
| [Android AVF Agent](module/module-agent/README.md) | Agent 配置、API、安全与启动探针 |
| [AVF Debian 发布](module/packaging/README.md) | `.deb` 构建、签名、首次安装、升级与回滚 |
| [AVF 安装与无损排障](docs/AVF_INSTALL_GUIDE.md) | Terminal、控制令牌、双服务健康检查与启动冲突恢复 |
| [iOS 与 watchOS](iOS/README.md) | Xcode、Bundle ID、Apple 签名、CallKit、PushKit 与真机测试 |
| [Docker 自建 Relay](push-relay-worker/self-hosted/PRIVATE-RELAY.md) | 扫码、同步、锁屏与熄屏验收、升级、备份及恢复 |
| [官方唤醒网关](push-relay-worker/wake-gateway/README.md) | 签名方配置 APNs、DeviceCheck、授权与撤销 |
| [Cloudflare Relay](push-relay-worker/README.md) · [ECS 完整版](push-relay-worker/self-hosted/README.md) | 自行运营 Apple 推送和 Dashboard |
| [VoWLAN 设计](docs/2026-09-11-vowlan-design.md) | 本地传输设计与协议边界 |
| [靠近配对](docs/nearby-pairing.md) · [Wi-Fi 和热点发现](docs/private-wlan-discovery.md) | 蓝牙辅助发现、局域网配对、热点与 Wi-Fi 并存时的排查步骤 |
| [APNs 接听与本地音频启动](docs/vowlan-first-call-startup.md) | 通话建立期间的前后台切换、音频归属和停止条件 |
| [VoBLE 真机测试矩阵](docs/voble-real-device-test-matrix.md) | 蓝牙模式配置、自动化结果、设备矩阵与尚未完成的硬件验收 |
| [Shizuku 13.6.0 PCM 回归](docs/shizuku-13.6.0-pcm-regression.md) | HyperOS 3 上升级 Shizuku 后 PCM 反复启动即退出；13.5.4 临时恢复 |
| [三星热点配对协议](docs/samsung-hotspot-pairing-protocol.md) | 配对、密钥派生、HMAC 与防重放 |
| [Codex 部署辅助](codex.md) | 面向 Codex 的全项目构建、验证与部署规则 |
| [Claude 部署辅助](claude.md) | 面向 Claude 的全项目操作顺序与安全约束 |
| [通用 LLM 上下文](LLM.txt) | 供其他 AI 工具读取的机器友好项目契约 |

## 全项目验证

```sh
./android-standalone/test.sh
./android/phone-control-app/test.sh
./android/phone-audio-bridge/build.sh
./android/phone-control-app/build.sh
(cd module/module-agent && go test ./...)
(cd module/avf-installerd && go test ./...)
./module/packaging/test.sh
(cd push-relay-worker && npm ci && npm run check && npm test && npm run test:runtime)
(cd push-relay-worker/self-hosted && npm ci && AIRSIM_TEST_STANDBY=1 npm test)
./iOS/scripts/test-private-relay.sh
sh iOS/scripts/test-notification-ownership.sh
sh iOS/scripts/test-cloud-sim-roster.sh
xcodebuild -project iOS/AirSIM.xcodeproj -scheme AirSIM \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build-for-testing
```

自动化验证不能代替 Android、iPhone、Apple Watch、AVF Linux、APNs sandbox/production 和公网 Relay 的真实链路验收。

## 安全与隐私

- AVF Agent、安装服务和 PCM 端口只能监听设备内部私网或 loopback。
- VoWLAN 控制请求必须验证时间戳、nonce 与 HMAC，配对密钥保存在平台安全存储中。
- 设备 Secret、Agent token、APNs `.p8`、`DASHBOARD_TOKEN`、签名私钥、真实号码和生产配置不得提交到仓库。
- 音频桥和中继按流处理通话音频。iPhone 用户手动录音时会在本机保存文件，见[录音与导出](iOS/README.md#iphone-本机通话录音)。日志中不得包含 PCM、完整短信、配置二维码、Push token 或认证材料。
- 紧急呼叫必须交回系统电话能力；AirSIM 不能作为紧急通信保障。
- Android App 无法绕过 OEM 固件或系统签名限制，强制开启被隐藏或移除的 AVF Linux 功能。

## 项目状态

AirSIM 持续开发中。安装包和对应的版本说明见[当前发布基线](#当前发布基线)。复现已发布版本时请检出对应标签，反馈源码构建问题时请附分支、提交号和两端设备型号。不同厂商的通话音频、热点发现、锁屏推送与后台恢复仍需真机联合验证。

## 项目趋势

[![AirSIM Star History Chart](https://api.star-history.com/svg?repos=kai-wu-cortex/AirSIM&type=Date)](https://www.star-history.com/#kai-wu-cortex/AirSIM&Date)

## 许可证

AirSIM 采用 [PolyForm Noncommercial License 1.0.0](LICENSE)：

- 允许个人学习、研究、实验、测试、业余项目，以及许可证列明的其他非商业用途。
- 允许在非商业目的下查看、修改和再分发，但必须随附许可证与 [Required Notice](NOTICE)。
- **不允许任何商业用途或预期商业应用**；商业授权需另行取得版权所有者的书面许可。
- 该许可证包含贡献者可授权范围内的专利许可，但不提供任何担保。
- 第三方组件继续适用其自身许可证，详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

禁止商业用途意味着本项目不符合 OSI 的 Open Source Definition。请使用“源码可见”或 “source-available”描述 AirSIM，而不要将其标注为 OSI 开源软件。
