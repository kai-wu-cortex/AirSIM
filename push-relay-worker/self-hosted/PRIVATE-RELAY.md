# Docker 自建 Relay 与扫码配置

[返回 AirSIM](../../README.md) · [iPhone 客户端](../../iOS/README.md#自建-relay-与官方唤醒) · [Android Standalone](../../android-standalone/README.md#自建-relay-与熄屏检查) · [唤醒网关运维](../wake-gateway/README.md)

这条路线适用于想自己托管通话、指令和短信的用户。先让 iPhone 在前台收信和通话，验证后再决定是否需要锁屏提醒。扫码只配置中继，安卓手机仍需与 iPhone 完成本地配对。

| 你的需求 | 应选方案 |
| --- | --- |
| 自己有服务器，希望扫码接入 | 按本页部署。服务器不需要 Cloudflare 账号、Apple 开发者账号或 APNs 私钥。iPhone 安装签名仍按原流程进行 |
| 已有同一套自建服务，还想在 iPhone 锁屏时接听 | 完成前台测试后看[官方唤醒](#3-选择是否需要官方唤醒)，需要签名方提供匹配的网关 |
| 要自己管理 Apple 推送、Dashboard 和完整客户端注册 | 直接看 [ECS 完整版](README.md) 或 [Cloudflare Worker](../README.md)，使用独立存储和凭据 |
| NAS 已有入口，只想连某一台安卓的 VoWLAN 网关 | 看[域名 TLS 直连](../../docs/self-hosted-tls-direct.md)，无需运行本页的容器 |

**操作导航**　[部署](#1-启动服务器) · [扫码](#2-在-iphone-扫码) · [唤醒](#3-选择是否需要官方唤醒) · [真机验收](#真机验收) · [隐私](#4-数据和隐私) · [更新与恢复](#5-日常操作与撤销) · [排障](#6-常见问题) · [开发验证](#7-开发验证)

## 1. 启动服务器

### 开始前

- **配套版本**　选用 `tether` 分支从 [`e11a97a`](https://github.com/kai-wu-cortex/AirSIM/commit/e11a97aac5e018e5c4fb1d761893a538044fa926) 起包含扫码功能的同一提交，构建服务端、iPhone 和 Android Standalone。v0.9.12 发布包、AVF Bridge 和 Debian Agent 没有这套扫码接口。
- **服务器**　准备 Docker Engine、支持 [`up --wait --wait-timeout`](https://docs.docker.com/reference/cli/docker/compose/up/) 的 Compose 插件、Git 和持久化磁盘。先确认 `docker info`、`docker compose version` 能正常执行。使用单独目录和项目。请勿在现有生产部署目录运行。
- **客户端标识**　先查 iPhone 主 App 的实际 Bundle ID。脚本默认 `com.eric3u.airsim`，仓库 Xcode 工程的 `com.example.airsim` 是占位符。自行签名后以实际安装包为准。下方 `org.example.airsim` 仅为示例，不能填扩展或 Watch 的标识。
- **可选 AI 辅助**　在 iPhone「设置 → 设备 → 云端 Relay」找到「AI 一键部署自建 Relay」。可点「展开全文」查看，或点「复制提示词」交给已获授权的服务器助手。模板不会读取手机配置、密钥或配对码。复制不会启动部署。二维码和配置链接只在自己的可信终端生成，不要贴进对话或工单。

### 取得源码

在新目录执行以下命令。已有对应源码时只需从仓库根目录进入 `push-relay-worker/self-hosted`。下文的 `./start.sh` 都在这个目录运行。

```sh
git clone --branch tether --single-branch https://github.com/kai-wu-cortex/AirSIM.git AirSIM-tether
cd AirSIM-tether/push-relay-worker/self-hosted
git rev-parse --short HEAD
```

### 选择一种 HTTPS 入口

**方式 A · 专用域名，推荐**　将域名直接解析到服务器，检查 A 和已发布的 AAAA 记录。确保公网 TCP 80、443 空闲且可达。脚本从本地源码构建镜像，启动独立 Compose 项目 `airsim-private`，容器中的 Caddy 管理证书。把示例域名和 Bundle ID 都换成自己的值。

```sh
ALLOWED_BUNDLE_ID=org.example.airsim ./start.sh relay.example.com
```

**方式 B · 只有公网 IPv4**　将上面的域名替换成真实、稳定的公网 IPv4，仍需开放 TCP 80 和 443。IP 模式通过 [Caddy ACME](https://caddyserver.com/docs/caddyfile/directives/tls) 申请 [Let's Encrypt 短期 IP 证书](https://letsencrypt.org/2026/01/15/6day-and-ip-general-availability/)。保持验证端口可用并保留证书卷。内网地址不能这样申请公网证书。

**方式 C · 已有 HTTPS 反向代理**　公网域名和证书由现有代理负责。以下示例的外部端口为 `8443`。若使用默认 HTTPS 端口，直接填域名，省略 `:443`。地址不带路径、查询串或末尾斜杠。

```sh
ALLOWED_BUNDLE_ID=org.example.airsim ./start.sh --external relay.example.com:8443
```

默认只映射宿主机 `127.0.0.1:8787` 至容器端口 `8080`。若有冲突，首次运行时在命令前加 `RELAY_LOOPBACK_PORT=18887` 并同步修改代理目标。以下适用于直接运行在同一宿主机上的 Caddy，其他容器里的 `127.0.0.1` 指向该容器自身。

```caddy
relay.example.com:8443 {
    reverse_proxy 127.0.0.1:8787
}
```

代理应原样转发 `/healthz`、`/v1/*`、`/v2/*`，允许 WebSocket 升级和超过 30 秒的长轮询。避免记录查询字符串、请求体和授权头。不要公开维护端口 `8789`、邀请接口、Docker 套接字或管理服务。这里没有供用户登录的 Dashboard。

### 检查服务并取得二维码

启动成功后，交互终端会自动显示一个一次性二维码。非交互运行只会提示下一步。先执行 `./start.sh status` 检查容器，再从外部网络检查公开地址。示例使用方式 A，方式 C 需写上实际外部端口。

```sh
./start.sh status
curl -fsS https://relay.example.com/healthz
```

| 返回字段 | 预期结果 |
| --- | --- |
| `ok`、`service` | `true`、`airsim-push-relay` |
| `capabilities.private_relay`、`capabilities.e2e_sms` | 均为 `1`。只看版本号不能区分扫码版和完整版 |
| `origin`、`private_bundle_id` | 与 iPhone 将要访问的完整 HTTPS 地址及主 App 标识一致 |
| `wake_gateway` | 默认空字符串。启用可选网关时为签名方指定的独立 HTTPS 地址 |

`/healthz` 成功只验证这条 HTTPS 请求。还要实测 WSS、双向通话和可选的锁屏推送。二维码过期或未显示时，在可信终端生成新码，每台 iPhone 各用一个。

```sh
./start.sh pair
```

## 2. 在 iPhone 扫码

1. 打开「设置 → 设备 → 云端 Relay」（部分布局为「连接与设备 → 云端 Relay」）中的「扫描自建 Relay 二维码」，允许相机访问。若相机不可用，可在服务器执行 `./start.sh pair --uri`，选择「粘贴配置链接 → 检查配置」。
2. 核对「将连接到」显示的完整 HTTPS 主机和端口，确认信任服务器后再继续。每个码有效 5 分钟，只允许一台 iPhone 领用。不要分享截图或把链接放进日志。配置码只携带地址、临时邀请和有效期。
3. **已有配对** 时，将两端连接至同一 Wi-Fi，让安卓 Agent 在线，选择「确认并同步」或「开启自建 Relay 并同步」。iPhone 在本地验证网关身份，再把新凭据和每台手机独立的短信密钥密封传给安卓。安卓先确认可达，保存后返回加密回执。其他兼容的已配对手机在本地重新连上时同步。系统保留纯本地配对，请勿为配置中继而关闭不希望启用的云端功能。
4. **尚未配对** 时，选择「确认配置，稍后添加设备」。到设备列表点「添加设备」完成 Android Standalone 配对，配对时启用云端连接，不勾选「仅本次配对不写入云端」。每台手机仍需完成 AirSIM 原有的设备配对。服务器二维码本身不能取得手机控制权。
5. 在「云端 Relay」查看「连接状态」，然后运行云端自检，核对安卓设备、卡槽与心跳。安卓切换服务器后会在下一轮注册时发送新心跳，旧服务器的退避时间不会沿用。若要强制测试中继音频，请把通话连接方式选为「云端」。选择「自动」时，同一 Wi-Fi 可能优先使用 VoWLAN。

出现「安卓回执未确认」时，保持两端在同一局域网并点「重试同步到安卓」。重复提交同一份配置不会覆盖第一次保留的旧配置。未确认时不应把设备当作已切换。恢复原配置前要让涉及的安卓手机都在本地可达。正在通话或处于纯本地模式时禁止切换。

### 看懂连接状态

打开 iPhone「云端 Relay」后，状态卡分开显示通话与短信的中继路径和锁屏唤醒路径。点按任一节点或唤醒标题可查看说明。页面在前台显示且允许云端连接时，自建模式约每 15 秒查询一次，其他模式约每 30 秒一次。右上角可以手动刷新。

| 位置 | 可以确认的情况 |
| --- | --- |
| 安卓 | 选中手机在最近 150 秒内上报了心跳。另一台手机的心跳不能替代它。 |
| 自建 Relay | iPhone 能用当前配置查询中继。双向音频仍需真实通话验证。 |
| iPhone | 「前台在线」表示自建收件箱连接成功。「待补收」表示有事件尚未保存。 |
| 官方唤醒 → APNs | 「已授权」表示授权有效且中继已确认。锁屏提醒还取决于 Apple 投递与 iPhone 通知权限。 |

在 Android Standalone 的「状态 → 云端 Relay」也能查看此图。安卓按本机收到的心跳回执判断，不能确定的 iPhone 状态标为「待确认」。点「诊断详情」可查看原有日志。

排查熄屏断连时，先看图下方的三项实时读数。

- **最近心跳**显示上次真正成功的心跳。安卓默认亮屏约 120 秒、熄屏约 60 秒尝试上报，系统休眠或网络退避可能推迟执行。若熄屏期间间隔超过 150 秒，安卓恢复后会显示最近一次异常间隔。
- **控制指令**显示当前设备的命令连接。心跳正常但控制连接中断时，接听、挂断等操作可能排队。旧版服务无法提供这项信息时，iPhone 会显示待确认。
- **通话媒体**只在通话期间检查当前设备的上下行帧。收到双向帧仍需通过试听验证麦克风、听筒和运营商音频桥。

新版 Android Standalone 连接自建 Relay 后会通过已认证的命令连接订阅待机探测。Relay 每分钟发送一次轻量探测，约 185 秒未续订便停止。只有安卓实际发送的心跳会更新在线时间，探测本身不会延长在线状态。小米等机型如果冻结后台应用或断开套接字，请在系统的 AirSIM 应用信息里检查后台自启动和省电策略。允许后台运行可能增加耗电。

两端均可从「实时状态」选择模拟情景，预览心跳超时、服务不可达或唤醒不可用。模拟开关只改变示例。切回「实时状态」后显示真实数据。真实唤醒开关由 iPhone 管理。

## 3. 选择是否需要官方唤醒

| 能力 | 仅自建，默认 | 开启官方唤醒 |
| --- | --- | --- |
| 设备注册、心跳、控制指令、云端媒体 | 自建服务器 | 自建服务器 |
| iPhone 前台来电与收信 | 自建收件箱长轮询 | 同一条长轮询，已及时确认的事件不再转交推送 |
| 锁屏、后台来电 | 无法保证实时响铃 | 官方网关向 Apple 提交 VoIP 推送，iPhone 用 CallKit 处理来电 |
| 锁屏、后台短信 | 再打开 App 补收 | 普通 APNs 提醒，过长时只提示新短信，打开 App 补收 |
| 自建服务器持有的 Apple 私钥、APNs 设备令牌 | 无 | 无 |

官方唤醒默认关闭。需要客户端签名方提供独立的 HTTPS 唤醒网关。未提供地址时保持默认即可。已有正式分配的唤醒地址时，可在首次启动的域名后另传该地址。例如 `./start.sh relay.example.com https://wake.example.com`。两处都是示例地址。现有部署可修改 `.private-relay.env` 中的 `WAKE_GATEWAY_URL` 后执行 `./start.sh update`。

iPhone 构建内置的 `AIRSIM_WAKE_GATEWAY_URL` 必须与自建服务器声明的 `WAKE_GATEWAY_URL` 完全一致，并且与 Relay 使用不同地址。不要把 Apple 私钥放到扫码版容器。仍需用户在「云端 Relay」手动开启「官方唤醒」。仅在授权时向固定网关提交 DeviceCheck 证明和设备推送令牌。系统推送受通知授权、网络和 iOS 调度影响，不能保证每次后台送达。未提供独立的 Watch 推送或远程 Live Activity 启动。运营方请看 [唤醒网关部署说明](../wake-gateway/README.md)。

### 真机验收

先用自己可控的测试号码。每次只改变一项条件，记录时间、选中的设备、SIM 和连接状态，不要把验证码、手机号码或录音贴到日志里。

| 步骤 | 操作 | 验收标准 |
| --- | --- | --- |
| 1. 确认走云端 | 完成同网同步后，在 iPhone「通话连接方式」选「云端」，换用蜂窝网络，保持 App 前台 | 自检对应正确设备和 SIM，安卓有新心跳，收件箱在线 |
| 2. 短信 | 给每张测试卡分别发一条内容不同的普通短信，并从 iPhone 回复测试号码 | 每条正文只出现一次，设备和卡槽正确，回复从选定卡发出 |
| 3. 通话 | 分别测试呼入和呼出，接通后交替说话至少 20 秒，两端各试一次挂断 | 双方都听得清，挂断同步。安卓「调试」查看 N4 媒体握手、N5/N6 下行、N7/N8 上行和 N9 收尾 |
| 4. 安卓熄屏 | 保持 iPhone 前台，让安卓熄屏超过 3 分钟，再看实时状态并重复呼入 | 期间有新心跳、控制连接可用，接听无需点亮安卓。只在解锁后恢复时先排查系统冻结 |
| 5. iPhone 锁屏 | 仅在已授权官方唤醒时测试。保持 AirSIM 在后台，正常锁屏后再发短信、拨入 | 检查一次短信提醒、解锁后正文、来电响铃和双向语音。若未开唤醒，只验收回到前台后的短信补收 |

测试结束后可把通话连接方式恢复为原来的选项。「模拟」仅用于查看示例状态，不能替代上述测试。

## 4. 数据和隐私

- 自建服务器承担信令和媒体中继。HTTPS/WSS 保护传输。服务器可处理通话号码、状态、转发的音频及外发短信指令，请只使用自己信任的服务器。第一阶段没有新增点对点媒体或语音端到端加密。
- 安卓收到的短信使用两端的短信密钥加密。缺少密钥时停止上传。自建收件箱每个配置最多保留 512 条未确认短信，最长 7 天。队列满时返回临时错误，安卓按已有策略重试。过大的短信仍受协议长度限制，完整正文需通过原有本地同步获取。
- 到达超过 15 分钟的历史短信只用于补收。已结束来电停止排队。已确认事件保留短期去重标识。APNs 有在途延迟，客户端还会按来电或短信身份去重。
- 可选官方网关接收随机投递凭据、事件类型、匿名事件标识、有效期和加密事件。超长短信只传提示所需的标识。它不接收媒体流、短信密钥、自建服务器设备密钥或明文通话号码。网络服务仍可观察来源 IP 和请求时间。
- 私有收件箱事件的外层密封使用服务器已知的配置凭据，保护发往唤醒网关的内容。它和两部手机专用的内层短信加密用途不同。

## 5. 日常操作与撤销

在 `push-relay-worker/self-hosted` 目录执行。

| 操作 | 命令 |
| --- | --- |
| 查看容器与健康状态 | `./start.sh status` |
| 再生成一个邀请 | `./start.sh pair` |
| 更新源码后重建、重新启动 | `./start.sh update` |
| 停止并保留数据卷 | `./start.sh stop` |

`./start.sh update` 使用当前目录里的代码重新构建，不会自动拉取 Git。它在交互终端中也会生成新邀请，请妥善保护输出。先核对目标版本，备份后再更新源码。升级完成后复查健康接口、两端同步和收发，不必重新扫码。

`.private-relay.env` 保存在当前目录且不进 Git。首次启动写入公网地址、TLS 模式、回环端口、主 App 标识与可选网关。若再次启动参数不一致，脚本会拒绝覆盖。自定义项目名 `AIRSIM_PRIVATE_PROJECT` 不在此文件中，重开终端后也要在每次管理前设置相同项目名。并行测试时请使用独立目录、项目名和不冲突的宿主机端口。

升级前请备份 `.private-relay.env` 和 Compose 的 `private_state` 数据卷。卷中有证书、注册信息和队列，备份时请停服并妥善保护副本。不要执行 [`docker compose down -v`](https://docs.docker.com/reference/cli/docker/compose/down/)，它会移除项目的数据卷。修改外部地址会导致手机保存的来源失效，切换前先在 iPhone 恢复原配置。只变更唤醒网关时旧授权不会发送到新地址。

关闭「官方唤醒」会同时撤销官方授权和自建服务器上的投递凭据。任一服务暂时不可用时，手机先停止接受该授权，保留撤销重试入口。切回旧服务器时，点「恢复原来的 Relay → 恢复原配置」，iPhone 协调安卓恢复本次配置前的注册与原短信密钥。首次配对前没有旧注册的设备，恢复后需按相应模式重新配置。离开自建服务前先补收重要短信，未读队列不会自动搬到另一台服务器。

- 若某台手机的恢复回执丢失，iPhone 会暂停自动同步。将这些手机连回同一 Wi-Fi，点「重试恢复原来的 Relay」。重复恢复不会覆盖已恢复的配置。
- 若自建服务器已确认停止投递，但官方唤醒网关不可达，仍可完成恢复。iPhone 在钥匙串里单独保留旧网关地址、随机路由、撤销凭据和清理期限，不保留投递凭据。云端连接开启时会在前台重试，也可点「重试撤销旧授权」。只向构建指定的相同地址重试。网关授权最长 30 天到期，手机在 31 天后的下次重试时清理这条记录。
- 若已启用官方唤醒，且两处都无法确认停用，请修复其中任一处的连接再重试恢复。纯本地模式下不会自动联网。

## 6. 常见问题

| 现象 | 检查项 |
| --- | --- |
| 首次启动卡在健康检查 | 查域名 A、AAAA 记录、防火墙、公网端口和系统时间。等待证书签发。已有代理时用 `--external` |
| 启动时显示 `Existing settings differ` | 在原目录核对 `.private-relay.env` 和项目名。若要更换公网地址，先在手机恢复旧配置。不要删除卷或覆盖其他实例 |
| 二维码无法识别 | 加宽终端，使用等宽字体，避免换行，重新生成或粘贴配置链接 |
| `/healthz` 正常却不能扫码 | 核对 `capabilities.private_relay` 和公开 `origin`，排除反向代理转错服务。检查时间和一次性邀请是否过期或已被使用 |
| 扫码提示标识不一致 | 核对 `ALLOWED_BUNDLE_ID` 和 iPhone 安装包的主 Bundle ID |
| 只看到原有地址输入框 | 确认 iPhone 和 Android Standalone 为新版构建。旧地址框用于旧式 Relay |
| 服务器正常，手机无法同步 | 排查局域网权限、路由器客户端隔离、通话状态、安卓是否允许云端连接和证书信任 |
| 有短信但锁屏无提示 | 检查 iPhone 是否启用官方唤醒、系统通知权限及运营方是否已提供匹配的网关 |
| 服务器地址正确但无法接通 | 检查反向代理是否允许 WSS、安卓是否有新鲜心跳和可用音频桥 |
| 安卓熄屏后心跳超时，iPhone 仍显示前台在线 | 点亮安卓屏幕，在 iPhone 刷新。若恢复，从安卓「设置 → 音频与权限 → 后台运行」进入系统，核对 AirSIM 自启动、后台联网和电量策略。系统选项因机型而异，应用不会自行更改。官方唤醒只负责通知 iPhone。 |

## 7. 开发验证

在仓库根目录运行。使用 Node.js 22.13 或以上版本、JDK、Android SDK 和 Xcode。测试使用合成数据和模拟 Apple 服务。`AIRSIM_TEST_STANDBY=1` 会额外等待一轮真实的待机探测。

```sh
./android-standalone/test.sh
./iOS/scripts/test-private-relay.sh
sh iOS/scripts/test-notification-ownership.sh
sh iOS/scripts/test-cloud-sim-roster.sh
(cd push-relay-worker && npm ci && npm run check && npm test && npm run test:runtime)
(cd push-relay-worker/self-hosted && npm ci && AIRSIM_TEST_STANDBY=1 npm test)
```

下面的跨端测试需要 macOS、Xcode、JDK 以及前述安卓测试产物。请在没有 `.private-relay.env` 的独立测试目录运行，用单独的 Docker 项目和回环端口，绝不要指向生产服务。

```sh
cd push-relay-worker/self-hosted
export AIRSIM_PRIVATE_PROJECT=airsim-tether-check-local
RELAY_LOOPBACK_PORT=24873 ./start.sh --external relay.example:8443
./test-docker-tls.sh
node smoke-private.mjs 24873
../../iOS/scripts/test-private-relay.sh --docker 24873
./start.sh stop
```

本地 TLS 测试禁用容器外部网络，使用容器内的临时 CA 验证域名及 IPv4 握手，不会更改系统信任。跨端测试使用 Vision 识别真实终端二维码，并把正式版编解码路径连接到测试用 JVM 和回环代理。公网证书签发、真实 Apple 推送、真机相机和运营商通话还需要单独验证。
