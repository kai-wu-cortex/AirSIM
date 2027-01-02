# 可选的 AirSIM 唤醒网关

[用户扫码配置](../self-hosted/PRIVATE-RELAY.md) · [锁屏与熄屏验收](../self-hosted/PRIVATE-RELAY.md#真机验收) · [iPhone 构建](../../iOS/README.md#签名与推送)

官方唤醒由签发 iPhone 客户端的运营方维护。每个客户端可保留运营方公布的固定地址，也可明确选择与本 App 签名和推送环境匹配的自定义网关。切换 Relay 不会自动修改网关。普通自建用户只需要 [Docker 自建 Relay](../self-hosted/PRIVATE-RELAY.md)，不需要提供 Apple 私钥。iPhone 默认地址为 `https://airsim-push.remotepilot.site`。默认地址只决定去哪里检查，服务是否可用以实际自检和投递为准。未配置网关或用户未开启时，保持前台轮询和离线短信补收。

## 生产网关

新版 AirSIM 正式构建默认使用的地址是 `https://airsim-push.remotepilot.site`。用户在扫码版 Relay 里填这个 HTTPS 源地址即可，具体步骤见[启用官方唤醒](../self-hosted/PRIVATE-RELAY.md#3-选择是否需要官方唤醒)。自建通话和短信继续由用户的 Relay 承载，启用唤醒需要用户在 iPhone 上单独授权。

此入口只接受匹配主 App 的 Apple 生产环境登记。用已包含自建功能的 TestFlight 或 App Store 构建做生产验收。使用开发签名的调试包应单独指定沙盒网关，扫码版的 `WAKE_GATEWAY_URL` 也要指向同一沙盒地址。分开使用推送密钥、系统用户、回环端口和数据目录，禁止按客户端提交的环境动态切换 Apple 服务。

### 由 Cloudflare Worker 提供同域入口

如果官方域名已绑定普通 Relay 的 Custom Domain，维护者可在其上增加一条仅覆盖 `https://<官方域名>/v1/wake/*` 的 [Worker Route](https://developers.cloudflare.com/workers/configuration/routing/routes/)。[唤醒 Worker](edge-worker.mjs) 单独部署。保留普通 Relay 的脚本、Custom Domain、存储和媒体绑定。采用 Nginx 直接分流时可以跳过这一步。

1. 在本目录将 [wrangler.edge.example.toml](wrangler.edge.example.toml) 复制为 `wrangler.edge.toml`。将 `pattern`、`zone_name` 和 `OFFICIAL_WAKE_PUBLIC` 改为自己的公开域名及所属区域。保留协议和路径范围，切勿设置 `custom_domain = true`。
2. 将 `OFFICIAL_WAKE_ORIGIN` 设为生产唤醒网关的 HTTPS 源地址。AirSIM 在阿里云保留固定公网 IPv4，使用覆盖该 IP 的受信任证书和 HTTPS 默认端口。填写 `https://<公网 IPv4>` 即可，无需添加域名或 `:443`。IP 回源使用[启用 TLS 的 Cloudflare TCP Socket](https://developers.cloudflare.com/workers/runtime-apis/tcp-sockets/) 和[受限的 HTTPS 请求](ip-https.mjs)。其他维护者也可以指定独立的 HTTPS 域名。地址不能含路径、指向沙盒或回到此 Worker。Apple 密钥、授权和推送令牌由源站网关保管。
3. 从本目录运行 `../node_modules/.bin/wrangler deploy --config wrangler.edge.toml --dry-run`。核对 Worker 名称和两项地址。首次上线可将路由限定为 `/v1/wake/healthz`，验证通过后再扩大至 `/v1/wake/*`。实际发布使用同一命令去掉 `--dry-run`。

Worker 只接受 `GET /v1/wake/healthz` 和 `POST /v1/wake/{enroll,revoke,deliver}`，不跟随重定向，不透传客户端的 Cookie 或鉴权头。扫码版容器里的 `WAKE_GATEWAY_URL` 应填写手机看到的**公开地址**。普通用户无需知道回源地址。网关不可用时，普通 Relay 保持工作。

发布前先检查回源，再核对下方两个公开接口的服务名。唤醒接口若返回 405 或普通中继服务名，表示分流尚未生效。发布后复查旧网关并保留其存量授权。首次部署需要回退时只移除新增的唤醒路径路由，后续升级则恢复独立唤醒 Worker 的上一版本和路由。保留普通 Relay 和网关数据。

### 维护者部署与验收

1. 使用无登录权限的 `airsim-wake` 系统账户。将独立 Node.js 运行时放在 `/opt/airsim-wake/bin/node`，将 `server.mjs`、`gateway.mjs` 和 `apple.mjs` 放入只读版本目录，使用 `/opt/airsim-wake/current` 指向该版本。
2. 在服务器上准备 `/etc/airsim-wake`，目录权限为 `root:airsim-wake 0750`。放入生产推送密钥 `push.p8` 和同团队的 DeviceCheck 密钥 `check.p8`，文件权限为 `root:airsim-wake 0640`。仅由 root 读取的 `production.env` 中只写 `APPLE_TEAM_ID`、`ALLOWED_BUNDLE_ID`、`APNS_KEY_ID` 和 `DEVICECHECK_KEY_ID` 四项。勿将普通 Relay 的整份配置交给唤醒服务。
3. 将 [systemd 单元](systemd/airsim-wake.service) 安装到 `/etc/systemd/system/`，首次运行 `systemctl daemon-reload` 和 `systemctl enable --now airsim-wake`。服务只监听 `127.0.0.1:8792`，状态目录为 `/var/lib/airsim-wake`，权限为 `0700`。先验证本机健康响应，再按下方说明接入 HTTPS。
4. 用以下命令依次确认服务、官方普通 Relay、官方唤醒。预期两个公网响应均为 HTTP 200，且分别标明 `airsim-push-relay` 和 `airsim-wake`。健康检查不会向 Apple 提交证明或发送通知。

```sh
systemctl show airsim-wake -p ActiveState -p NRestarts
curl -fsS http://127.0.0.1:8792/v1/wake/healthz
curl -fsS https://airsim-push.remotepilot.site/healthz
curl -fsS https://airsim-push.remotepilot.site/v1/wake/healthz
```

5. 最后在已授权的生产签名测试机上完成登记、锁屏短信、真实来电与撤销验收。仅凭 HTTP 200 无法验证 Apple 是否接受设备证明或实际投递。

## 测试与部署

单个实例服务一个 Apple 环境和一个主 App Bundle ID。请为测试单独分配主机名、端口、系统用户、SQLite 目录和沙盒凭据，勿复用生产 Relay 配置。使用 Node.js 22.13 或更高版本，服务端只用内置模块。

在 `push-relay-worker/wake-gateway` 下用受限用户运行。私钥放在仓库和镜像外，仅授予该用户读取权限。建议由服务管理器注入环境变量并在重启时恢复服务。示例中的标识和文件都需替换。

```sh
export APPLE_ENVIRONMENT=sandbox
export ALLOWED_BUNDLE_ID=com.example.airsim
export APPLE_TEAM_ID=YOUR_TEAM_ID
export APNS_KEY_ID=YOUR_APNS_KEY_ID
export APNS_P8_PATH=/run/secrets/airsim-apns.p8
export DEVICECHECK_KEY_ID=YOUR_DEVICECHECK_KEY_ID
export DEVICECHECK_P8_PATH=/run/secrets/airsim-devicecheck.p8
export WAKE_DATA_DIR=/var/lib/airsim-wake-sandbox
export WAKE_PORT=8792
node server.mjs
```

服务只监听 `127.0.0.1`，默认端口 `8792`。请让单个进程独占数据目录。专用网关可使用受信任的 HTTPS 域名终止 TLS。与官方普通 Relay 共用入口时，按下方的路径分流配置。下面是 Caddy 示例，使用自己的测试域名替换示例值。

```caddy
wake-test.example.com {
    @allowed path /healthz /v1/wake/healthz /v1/wake/enroll /v1/wake/revoke /v1/wake/deliver
    handle @allowed {
        reverse_proxy 127.0.0.1:8792
    }
    respond 404
}
```

- 禁止记录请求体、响应体、推送令牌、邀请、签名和授权凭据。入口另外设置连接数和请求速率限制。服务内已有单实例速率限制、每路投递限制、16 KiB 请求上限、有效期与去重检查。
- 用 `curl -fsS https://wake-test.example.com/v1/wake/healthz` 检查 HTTP 200、`"ok":true` 和 `"service":"airsim-wake"`。这只验证服务就绪。Apple 签名和实际投递仍需在沙盒真机验证。
- 标准入口缺少密钥时会停止启动。运维方若需先验证隔离测试环境的 TLS，可用 `wakeServer(null)` 绑定回环地址。此时健康检查、登记、撤销和投递均返回 503。配好密钥后用完整的网关重启测试服务。请勿让反向代理把 503 改写成成功。
- `APPLE_ENVIRONMENT` 支持 `sandbox` 或 `production`。保持签名的推送环境、App 的 `AirSIMAPNSEnvironment` 与服务端一致。服务主动访问固定的 Apple DeviceCheck 和 APNs 地址。不要将 APNs 或 DeviceCheck 私钥放进自建 Relay 配置、二维码或客户端。

## 官方普通 Relay 与唤醒共用 HTTPS 入口

本节仅供维护官方服务的开发者使用。用户的扫码版 Relay 仍部署在用户自己的服务器上。官方普通 Relay 和官方唤醒可共用公网 IP 和 443。二者按路径进入不同的回环服务，Apple 凭据只由各自受信任的服务管理。

| 公网路径 | 目标 | 检查结果 |
| --- | --- | --- |
| `/healthz` | 普通 Relay，`127.0.0.1:8787` | `airsim-push-relay` |
| `/v1/wake/healthz` | 官方唤醒，`127.0.0.1:8792` | `airsim-wake`，且 `ok=true` |
| `/v1/wake/enroll`、`/v1/wake/revoke`、`/v1/wake/deliver` | 官方唤醒，`127.0.0.1:8792` | 只转交对应的 POST 请求 |
| 其他路径，包括 WebSocket 和通话 | 原普通 Relay | 保持原有路由 |

在隔离环境启动与签名匹配的网关后，可用 [IP 入口生成器](../self-hosted/configure-ip.mjs) 输出候选配置。以下命令不替换运行中的配置。

```sh
node ../self-hosted/configure-ip.mjs 118.178.109.247 /tmp/airsim-wake-candidate.conf --tls --wake
nginx -t -c /tmp/airsim-wake-candidate.conf
```

正式环境先比对现有配置、证书和回环端口，再按运维流程发布。已有自定义入口时，将生成器导出的 `wakeHTTP` 放到 `http` 块，`wakeLocation` 放到对应的 HTTPS `server` 块。前者定义限流区，后者只对四条唤醒路径启用限流。保留现有 ACME、WSS 与其他应用配置。先备份并验证候选配置，再对 `airsim-relay-https` 执行平滑重载。不传 `--wake` 时生成器保留原有路由。回退时恢复原配置。上线后分别验证两个 HTTPS 健康接口和原有 WSS，再用匹配的客户端验证锁屏推送。HTTP 405 或普通 Relay 的响应不能证明官方唤醒可用。

旧版独立网关可继续提供 `/healthz`。iPhone 仅在 `/v1/wake/healthz` 返回 404 或 405 时才检查同一地址的旧路径，响应必须标明 `airsim-wake`。不会把普通 Relay 当作唤醒服务。

## 配置对照

| 核对项 | 对应位置 |
| --- | --- |
| 主 App 身份 | iPhone 主 App Bundle ID、扫码版和本服务的 `ALLOWED_BUNDLE_ID` 必须一致 |
| 网关地址 | iPhone 当前选择的网关、扫码版 `WAKE_GATEWAY_URL` 和中继健康接口的 `wake_gateway` 必须一致。`AIRSIM_WAKE_GATEWAY_URL` 只提供默认值。官方唤醒可与官方普通 Relay 共用 HTTPS 入口。用户的扫码版 Relay 只需配置已选定的网关地址 |
| 推送环境 | 签名 profile、App 构建配置与 `APPLE_ENVIRONMENT` 匹配。测试与正式环境分别部署 |
| 可用性 | 网关 `/v1/wake/healthz` 返回 `airsim-wake`，扫码版 `/healthz` 返回 `airsim-push-relay`。两项成功后仍需真机注册和接收测试 |

## 两端启用

1. 官方地址已内置。沙盒测试时可在 iPhone 主 App 构建命令中覆盖 `AIRSIM_WAKE_GATEWAY_URL=https://wake-test.example.com`。应为完整的 HTTPS 来源，省略末尾斜线、路径和默认端口。用 Xcode 构建时可将该值作为独立的 `xcodebuild` 参数传入。若写入 `.xcconfig`，请留意 `//` 注释规则，检查构建产物的 `Info.plist` 内 `AirSIMWakeGatewayURL` 是否完整。
2. 在部署扫码版的服务器上从 `push-relay-worker/self-hosted` 目录执行 `ALLOWED_BUNDLE_ID=com.example.airsim ./start.sh relay-test.example.com https://wake-test.example.com`。已有测试实例可修改 `.private-relay.env` 的 `WAKE_GATEWAY_URL` 后执行 `./start.sh update`。请将第一个地址替换为你部署的扫码版 Relay，第二个地址填入 iPhone 选定的唤醒网关。请勿把扫码版 Relay 本身设置为推送令牌的接收方。
3. 在 iPhone「设置 → 设备 → 云端 Relay → 使用自建 Relay → 服务器配置」扫码。可在扫码前后点「编辑唤醒网关」，保留「官方默认」或选择「自定义」并明确保存。使用 AI 部署时，需在复制前选择「指定部署参数（可选）→ 提示词中包含唤醒网关」。扫描二维码不会自动采纳服务器返回的网关。更换地址会停用旧授权，只向旧地址重试撤销。
   在「云端连接自检」分别检查「官方唤醒」或「自定义唤醒」以及「自建 Relay」。前者只访问本机选择的网关，后者只验证中继并核对其 `wake_gateway`。在「服务器配置」点「检查网关连接」可执行启用前联合核对。确认后手动开启唤醒。首次开启和续期前都会核对地址并匿名检查网关。预检失败时不会发送推送令牌，前台收取仍可使用。
4. 先在前台验证来电和收信，再在测试机锁屏后验证真实来电、挂断、短信和关闭唤醒。关闭后应停止新的唤醒请求，并能在前台补收。不要用虚假 VoIP 通知做存活探测。

## 数据边界与故障处理

| 请求 | 发起方 | 内容 |
| --- | --- | --- |
| `POST /v1/wake/enroll` | iPhone | DeviceCheck 证明、通知与 VoIP 令牌、签名环境、主 App 标识、随机路由、投递凭据和撤销凭据 |
| `POST /v1/wake/deliver` | 自建 Relay | 随机路由、投递凭据及加密事件。超长短信可只发通用提示 |
| `POST /v1/wake/revoke` | iPhone | 随机路由与撤销凭据。投递凭据无权更改或撤销授权 |

网关仅使用固定的推送类型、主题和提示模板。真实来电走 VoIP，通话归属变化走后台通知，短信走普通提醒。请求不含自建主机名、明文号码、短信正文、音频、自建身份密钥或短信密钥。网关仍能看到 IP、投递时间、事件类别和大小。DeviceCheck 用于验证所提交的设备证明，不能据此认定用户身份。

SQLite 仅保存路由与凭据的摘要、加密的推送令牌、临时证明摘要和去重记录。授权有效期 30 天，App 回到前台时按天或令牌变化续期。过期记录定期清除，撤销时删除授权。自建服务器停机不影响独立撤销官方授权。网关暂时不可达时在手机保留撤销重试状态。切换网关域名前须先让用户撤销旧授权，并为迁移保留旧域名和旧构建的撤销窗口。

网关对明确的临时错误允许有限重试。遇到投递结果不明确的连接中断时保留去重标识，避免重复响铃。用户仍可在前台从自建服务器收取未确认事件。锁屏送达依赖系统调度。请参阅 Apple 的 [DeviceCheck 服务端接口](https://developer.apple.com/documentation/devicecheck/accessing-and-modifying-per-device-data) 与 [PushKit 来电处理要求](https://developer.apple.com/documentation/pushkit/responding-to-voip-notifications-from-pushkit)。

## 运维与恢复

- 将 `WAKE_DATA_DIR` 放在持久化存储，保护其中的 `wake.sqlite` 及其伴随文件。备份时在维护窗口停止本实例写入并完整保存目录，在隔离环境验证恢复。勿将测试库复制到生产环境。
- 若手机无法打开唤醒，先排查地址、主 App 和签名环境，再检查 DeviceCheck、通知授权、VoIP 令牌和网关日志的状态码。不要收集完整请求或令牌。若安卓熄屏后不能接听，请另查[安卓心跳和控制连接](../../android-standalone/README.md#自建-relay-与熄屏检查)。
- 下线前让用户关闭「官方唤醒」或「自定义唤醒」，核对服务端停止投递。手机提示「重试撤销唤醒」或「重试撤销旧授权」时，应保留原地址的撤销入口。不要通过清空数据库来模拟正常撤销。

## 本地测试

在 `push-relay-worker` 运行 `node --test test/wake-gateway.test.mjs test/official-wake.test.mjs` 和 `npm run test:runtime`，再进入 `self-hosted` 执行 `npm ci && npm test`。测试使用临时数据库、生成的测试密钥、模拟 Apple 回执和回环网关，覆盖同域和旧地址之间的授权、去重及撤销，不会发送真实通知。iPhone 侧可在仓库根目录运行 `./iOS/scripts/test-private-relay.sh`，覆盖唤醒授权、网络失败回滚、离线撤销重试和切换中断。
