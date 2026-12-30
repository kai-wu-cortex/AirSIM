# AirSIM 全项目 Claude 部署辅助

## 选择本次部署路径

以当前请求和[根 README](README.md)为准。下方带日期的记录只用于版本追溯，不是本次操作授权。部署、推送和发布需分别核对当前请求的范围。

- **个人扫码自建**　从 [Docker 操作指南](push-relay-worker/self-hosted/PRIVATE-RELAY.md) 开始，核对 `tether` 同一提交的 iPhone、Android Standalone 和服务器。`push-relay-worker/self-hosted/start.sh` 管理独立容器。默认使用前台收件箱，部署服务器无需 Cloudflare 或 Apple 凭据。后文 Wrangler 与 Dashboard 的配置只适用于完整 Worker。
- **可选锁屏提醒**　先核对[签名方网关](push-relay-worker/wake-gateway/README.md)、主应用标识和 Apple 环境。网关独立部署，由用户在 iPhone 主动授权。不要把网关的私钥放进扫码版 Relay。
- **独立完整推送**　按 [ECS](push-relay-worker/self-hosted/README.md) 或 [Cloudflare](push-relay-worker/README.md) 各自的手册配置。NAS 转发 VoWLAN 使用[域名 TLS 直连](docs/self-hosted-tls-direct.md)。
- **验收**　使用非交互输出避免启动时生成邀请。让用户在可信终端运行 `./start.sh pair`。不得在对话、日志或提交中显示邀请码、配置链接或令牌。按[真机验收表](push-relay-worker/self-hosted/PRIVATE-RELAY.md#真机验收)分别报告服务健康、安卓熄屏心跳、双向通话、短信和 iPhone 锁屏提醒。

## 历史版本记录

2026-10-31 发布准备：Apps `v0.9.8.20`，Android `0.9.8.20 (125)`、Apple `0.9.8 (152)`，见 `docs/releases/0.9.8.20.md`。本轮授权提交推送 VoBLE、GitHub Release 与 TestFlight 上传；不部署 Worker、不发布 Linux Agent、不改变现有 Latest 标记。TestFlight 使用 production APNs，上传／处理／外测可用分别核实。下文旧候选与授权仅为历史记录。

未发布试验性功能：NAS／软路由自建域名 TLS 直连见 `docs/self-hosted-tls-direct.md`。支持 HTTPS 域名首次配对，以及已配对设备主动添加 HTTPS／PCM TLS 路由；沿用 Android 私网网关和 HMAC／身份验证。首次配对使用临时 TLS 入口，不直接暴露安卓明文配对或 AVF 内部端口，不新增后台推送。修改时同步 iPhone 与 Watch 的可选 `pcm_tls` 字段，保留旧路由解码、设备绑定、关闭／删除清理及通话路径固定。

2026-10-19 发布准备：Apps `v0.9.8.1`，Android `0.9.8.1 (95)`、Apple `0.9.8 (95)`，见 `docs/releases/0.9.8.1.md`。本轮用户已授权提交推送、应用 Release和Xcode TestFlight上传；不部署 Relay／新增 workflow／发布新 Linux Agent，不设 Apps 为Latest。下文旧候选状态为历史记录。

2026-10-18 应用发布准备：Apps `v0.9.8`，Android／Apple `0.9.8 (92)`，见 `docs/releases/0.9.8.md`。推荐 Android 10–13 安装 Standalone；本地双通道与设备归属、配对／Verbose 和云端挂断确认修复仍须按说明区分测试与真机验收。本次不部署 Relay、不新增 workflow、不发布新 Linux Agent 二进制；TestFlight 状态以 Apple 实际回执为准。以下旧基线保留追溯。

工作区候选 build 85 的 Wi-Fi 返回恢复见 `docs/vowlan-network-return.md`：安卓网络变化重发 NSD 并隔离旧回调，iOS 有限次重新发现认证。固定云端不变、通话中不换链路、不新增 Relay 查询定时器。未安装／发布／锁屏真机验收，不承诺系统挂起或 OEM 强停后的即时恢复。

工作区候选 build 84 的 iOS 本机短信删除、安卓身份约束音频 Watchdog 与 VERBOSE TXT 导出见 `docs/sms-deletion-audio-watchdog.md`。未安装或发布，不得将系统静音标志视为物理无声或真机验收。

AirSIM 由 Android 手机承载蜂窝通话与短信，iPhone 通过 VoWLAN、VoBLE 或云端 Relay 使用这些能力。Watch 的独立推送需匹配的完整服务。

历史发布基线（2026-10-14）：Apps `v0.9.7.1`，Android `0.9.7.1 (81)`，iOS `0.9.7 (81)`；Android 10–13 修复版推荐安装 Standalone。兼容用 AVF Agent 保持 `v0.4.6`（Debian `0.4.6-1`），Relay 协议 `0.2.1`。GitHub IPA 为 unsigned 重签包；维护者通过 Xcode 单独上传 TestFlight，上传、处理和审核状态不能混为一谈。维护者 AirSIM Relay 为 `https://airsim-push.remotepilot.site`；DJOneHub 的 `https://push.remotepilot.site` 不得用于 AirSIM。历史 Release 文档中的旧版本号属于归档事实，不能机械替换。

本版改动：iOS「配对安卓手机」的本地配对开关仅控制本次配置包，不写全局模式；Agent 自动注册须保护该本地配置，配对与在途 Agent 写入串行化。Android API 29+ 兼容分支见共享 README；旧 AVF 恢复在 API 34 以下采用可点击通知，不调用新 ActivityOptions 方法。云端挂断代际隔离与 PCM 抖动优化见 `docs/cloud-pcm-resilience.md`，用户已反馈本轮真机挂断 UI 不再重现、声音更稳；不代表全机型/弱网/Watch 验收。

## 开始前

工作区候选 build 83 增加手动 IP＋配对端口，见 `docs/manual-ip-pairing.md`；尚未发布／真机 Tailscale 验收。保留六位码加密、HMAC 和 PCM 单会话；地址保存不等于在线，重连需验证身份。Android 回环代理用于 userspace Tailscale，不得暴露 AVF `8575/8576` 或 Shell `7580`。删除清理保存地址，断链只结束绑定通话，过期异步回调不可覆盖新端点。

依次完成：

1. 阅读根目录 `README.md`。
2. 阅读目标子目录的 `README.md`、源码和测试。
3. 运行 `git status --short`，保留用户现有改动。
4. 用 `rg` 查找跨端协议、环境变量、端口或 Bundle ID 的全部引用。
5. 只修改任务需要的文件，并同步相关测试与文档。
6. 安装、配对或恢复任务还要阅读 `docs/AVF_INSTALL_GUIDE.md` 与 `LLM.txt`；今后相关修改同步更新根目录和对应组件 README、安装指南、`LLM.txt`、`codex.md`、`claude.md`。

不要依赖旧品牌、旧部署域名或记忆中的 Cloudflare/Apple 行为。当前源码和锁定版本是事实来源。

## 系统边界

- `android-standalone`：推荐的单 APK 构建入口；复用 Android 实现并启用内置 Agent，不依赖 AVF Linux。
- `android/phone-control-app`：三星默认电话角色、Android Telecom、短信、VoWLAN、配对、AVF 启动引导和安装管理。
- `android/phone-audio-bridge`：Shizuku `UserService`，负责双向通话 PCM。
- `module/module-agent`：AVF Linux 中的设备状态、控制 API、Relay 与媒体编排。
- `module/avf-installerd`：独立救援安装服务，只安装通过签名和包元数据校验的 Debian 包。
- `module/packaging`：单一 `arm64` Debian 包、systemd 单元、签名与首次安装脚本。
- `iOS`：iPhone、Apple Watch、CallKit、PushKit、ActivityKit、短信和传输选择。
- `push-relay-worker`：Cloudflare Worker、KV、Durable Objects、APNs、Dashboard 与 WebSocket。

跨组件协议变更必须同时更新生产者、消费者、模型、测试和文档。不得只让一端编译通过。

## 强制安全规则

1. AVF Agent、installerd 和 PCM 只能监听内部私网或 loopback。
2. VoWLAN 必须保留时间戳、nonce、HMAC、路由白名单和大小限制。
3. 通话 PCM 不落盘，日志不能包含 PCM、完整短信、Push token 或 Secret。
4. Agent 不得自行更新；更新、修复和回滚只能由独立 installerd 执行。
5. installerd 不得执行任意 shell，也不得接受错误包名、非 `arm64` 或未签名包。
6. 紧急呼叫交给系统电话能力，不得宣称 AirSIM 可承担紧急通信。
7. 普通 Android App 不能绕过 OEM 或系统签名限制强制开启被隐藏/删除的 AVF 功能。
8. AVF 的 `/api/health` 只证明 Agent 可达；`8576` installerd、控制 token 与真实电话链路必须分别验证。不要硬编码唯一 AVF 网段，也不要用清除 Terminal 数据或删除 `current.deb` 作为常规修复。

v0.4.5 是一次签名信任根迁移：v0.4.4 的私钥未留存，旧 installerd 会拒绝新签名。已有 `0.4.4-1` 的设备必须在 AVF Terminal 执行经核对的 `rotate-avf-key.sh`，保留旧包和状态，之后才恢复 App 内签名更新。新发行私钥只存在于仓库外的受限存储与 GitHub Actions Secret `AIRSIM_RELEASE_PRIVATE_KEY_PEM`；签名操作不得回显或提交私钥。具体步骤见 `docs/AVF_INSTALL_GUIDE.md`。

严禁提交或回显：`APNS_P8`、`DASHBOARD_TOKEN`、Cloudflare API token、Apple `.p8`、设备 Secret、Agent token、HMAC、Debian 发布私钥、Android keystore、Apple 证书/profile、真实号码和短信内容。

## Apple 签名规则

`com.example.airsim` 是源码仓库中的占位符。每位部署者必须用自己的 Apple Developer Team 重新配置：

- 主 App：部署者的唯一 Bundle ID。
- Watch App：主 Bundle ID 加 `.watchkitapp`。
- Live Activity：主 Bundle ID 加 `.liveactivity`。
- Notification Service Extension：主 Bundle ID 加 `.notificationservice`，与主 App 共用钥匙串组 `$(AppIdentifierPrefix)airsim.e2e-sms`（端到端加密云端短信）。
- 测试 Target：主 Bundle ID 加 `.tests`。
- Watch companion 标识：等于主 App Bundle ID。
- Relay `ALLOWED_BUNDLE_ID`：等于主 App Bundle ID。

只改 Team 或签名证书而保留他人的 Bundle ID 不可行。Debug token 对应 APNs sandbox，TestFlight/App Store token 对应 production；不能混用。

## Cloudflare 完整版 Relay 规则

部署完整 Worker 时必须使用自己的 Cloudflare 账户、KV、Durable Objects 和自定义域名。维护者 AirSIM Worker 是 `airsim-push-relay`，地址为 `https://airsim-push.remotepilot.site`，只允许 `com.eric3u.airsim`；它不是第三方重签 App 的公共服务。DJOneHub 的 `https://push.remotepilot.site` 必须保持独立，AirSIM 不得接管其 hostname、KV、Durable Objects 或 Dashboard token。客户端和 Agent 不能把任何历史域名当作硬编码依赖。

截至 2026-10-08，维护者部署只完成了健康检查与 Dashboard 鉴权验收，AirSIM 环境尚无设备注册；不得据此宣称真实 APNs、Agent 心跳或云端 PCM 已通过。

`APNS_P8` 与 `DASHBOARD_TOKEN` 是必需 Worker Secret：

```sh
npx wrangler secret put APNS_P8 --config wrangler.toml
npx wrangler secret put DASHBOARD_TOKEN --config wrangler.toml
npx wrangler secret list --config wrangler.toml
```

`wrangler.example.toml` 的 `[secrets] required` 只声明名称，不保存值。Secret 不能写入 `[vars]`、Git、构建产物或日志。执行 `secret put` 和生产 `deploy` 都是外部状态变更，只有用户明确要求时才能执行。

## 许可证边界

AirSIM 使用 `PolyForm-Noncommercial-1.0.0`，只授权个人学习、研究、实验及许可证列明的其他非商业用途。不得把项目描述为 OSI 开源软件，也不得协助将 AirSIM 用于收费服务、商业产品、企业内部商业目的或其他预期商业应用，除非用户能提供版权所有者的单独书面商业许可。修改、构建或再分发时必须保留根目录 `LICENSE`、`NOTICE` 和适用的第三方声明。

## 标准验证

```sh
./android/phone-control-app/test.sh
./android/phone-audio-bridge/build.sh
./android/phone-control-app/build.sh
sh ./android/phone-control-app/verify-apk.sh
(cd module/module-agent && go test ./...)
(cd module/avf-installerd && go test ./...)
./module/packaging/test.sh
(cd push-relay-worker && npm test && npm run check)
xcodebuild -project iOS/AirSIM.xcodeproj -scheme AirSIM \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build-for-testing
```

按变更范围运行最小充分验证。修改协议或共享配置时运行两端测试；发布前运行全套。文档变更至少执行 `git diff --check`、相对链接检查和敏感值扫描。

## 部署顺序

1. 构建并安装三星 Android App，设置默认电话角色并授权 Shizuku。
2. 启动 AVF Linux，按 `docs/AVF_INSTALL_GUIDE.md` 在 Debian Terminal 中执行带 `pipefail` 和超时的签名安装命令；App 按钮只负责复制，不能替用户在来宾系统执行。已有 `current.deb` 且 `8576` 不可用时应恢复 installerd，而非删除回滚包。运行 `sudo airsim-avf-pair`，保存当前动态 AVF 地址与控制 token。源码引导脚本的修复只有在明确授权发布新 Release 后才会进入线上命令。
   若报 `udev` 与 `libudev1` 精确版本依赖冲突，先读取 `apt-cache policy` 和 `sudo apt-get -s -f install` 的模拟结果，不自动运行 `apt --fix-broken install`；引导脚本要在安装 Agent 前检查现有 Debian 包状态。
3. 分别验证 `8575` AirSIM Agent（`product=airsim`）、`8576` installerd、音频桥和 Android Telecom 控制面。现有 DJOneHub 保留在 `7575`；旧 AirSIM Release 会与它冲突，不能用于共存安装。Terminal 的 `VM is not in stopped state` 应先无损排查启动冲突，不归因于 Agent 包。
4. 使用部署者自己的 Apple 身份配置并签名 iOS/watchOS 工程。
5. 如需远程模式，创建独立 Relay 资源、设置 Secret、dry-run 后再部署。
6. 先验证 VoWLAN，再验证公网 Relay、APNs sandbox/production 和 Watch 链路。
7. 完成三星来电/去电、短信、双向音频、后台唤醒、断网、重启和回滚验收。

## 报告格式

最终回复要区分：

- 已修改与已验证。
- 尚未执行的真机或生产操作。
- 需要用户提供的账户、设备、签名或域名条件。
- 已知风险与下一步。

不要把 dry-run 写成部署成功，不要把模拟器编译写成真机可用，也不要把代码中的能力写成已经通过运营商网络验收。
未发布 Relay 定向命令实现见 docs/relay-agent-routing.md：多安卓连接分槽，命令/通话固定归属，HTTP/WSS 冷却避免重复请求放大。必须另行授权按 Relay → Android/AVF → Apple 上线；未部署或发布。
# 2026-10-16 应用发布更新

Apps `v0.9.7.2`：Android `0.9.7.2 (91)`、iOS `0.9.7 (91)`，见 `docs/releases/0.9.7.2.md`。推荐 Android 10–13 升级 Standalone。三星最低音量物理效果待复验；不随本次应用发布部署 Relay 或发布 Linux Agent。上文旧基线保留追溯。
# 工作区补充：应用更新（2026-10-19，未发布）

iOS／Android 首次安装或升级后的离线说明、设置重看与应用新版检查见 `docs/app-updates.md`。与 AVF Linux Agent 的 Latest／Debian 更新独立，每日自动尝试包含失败、手动可重试，不自动下载、安装或发布。发布时维护包内说明，Android 同版本比较需资产名含 `-buildNN`，不能借用 iOS build。
