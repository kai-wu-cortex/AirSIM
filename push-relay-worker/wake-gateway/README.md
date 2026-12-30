# 可选的 AirSIM 唤醒网关

[用户扫码配置](../self-hosted/PRIVATE-RELAY.md) · [锁屏与熄屏验收](../self-hosted/PRIVATE-RELAY.md#真机验收) · [iPhone 构建](../../iOS/README.md#签名与推送)

这里的服务由签发 iPhone 客户端的运营方维护。普通自建用户只需要 [Docker 自建 Relay](../self-hosted/PRIVATE-RELAY.md)，不需要提供 Apple 私钥。仓库没有预置线上网关。未配置网关或用户未开启时，保持前台轮询和离线短信补收。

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

服务只监听 `127.0.0.1`，默认端口 `8792`。请让单个进程独占数据目录。反向代理在单独的受信任 HTTPS 域名终止 TLS。下面是 Caddy 示例，使用自己的测试域名替换示例值。

```caddy
wake-test.example.com {
    @allowed path /healthz /v1/wake/enroll /v1/wake/revoke /v1/wake/deliver
    handle @allowed {
        reverse_proxy 127.0.0.1:8792
    }
    respond 404
}
```

- 禁止记录请求体、响应体、推送令牌、邀请、签名和授权凭据。入口另外设置连接数和请求速率限制。服务内已有单实例速率限制、每路投递限制、16 KiB 请求上限、有效期与去重检查。
- 用 `curl -fsS https://wake-test.example.com/healthz` 检查 HTTP 200、`"ok":true` 和 `"service":"airsim-wake"`。这只验证服务就绪。Apple 签名和实际投递仍需在沙盒真机验证。
- 标准入口缺少密钥时会停止启动。运维方若需先验证隔离测试环境的 TLS，可用 `wakeServer(null)` 绑定回环地址。此时健康检查、登记、撤销和投递均返回 503。配好密钥后用完整的网关重启测试服务。请勿让反向代理把 503 改写成成功。
- `APPLE_ENVIRONMENT` 支持 `sandbox` 或 `production`。保持签名的推送环境、App 的 `AirSIMAPNSEnvironment` 与服务端一致。服务主动访问固定的 Apple DeviceCheck 和 APNs 地址。不要将 APNs 或 DeviceCheck 私钥放进自建 Relay 配置、二维码或客户端。

## 配置对照

| 核对项 | 对应位置 |
| --- | --- |
| 主 App 身份 | iPhone 主 App Bundle ID、扫码版和本服务的 `ALLOWED_BUNDLE_ID` 必须一致 |
| 网关地址 | iPhone 的 `AIRSIM_WAKE_GATEWAY_URL`、扫码版的 `WAKE_GATEWAY_URL` 和 Relay 健康接口的 `wake_gateway` 必须一致。省略路径、尾斜杠和默认端口 |
| 推送环境 | 签名 profile、App 构建配置与 `APPLE_ENVIRONMENT` 匹配。测试与正式环境分别部署 |
| 可用性 | 网关 `/healthz` 返回 `airsim-wake`，扫码版 `/healthz` 返回 `airsim-push-relay`。两项成功后仍需真机注册和接收测试 |

## 两端启用

1. 给 iPhone 主 App 的构建设置传入 `AIRSIM_WAKE_GATEWAY_URL=https://wake-test.example.com`。应为完整的 HTTPS 来源，省略末尾斜线、路径和默认端口。用 Xcode 构建时可将该值作为独立的 `xcodebuild` 参数传入。若写入 `.xcconfig`，请留意 `//` 注释规则，检查构建产物的 `Info.plist` 内 `AirSIMWakeGatewayURL` 是否完整。
2. 在部署扫码版的服务器上从 `push-relay-worker/self-hosted` 目录执行 `ALLOWED_BUNDLE_ID=com.example.airsim ./start.sh relay-test.example.com https://wake-test.example.com`。已有测试实例可修改 `.private-relay.env` 的 `WAKE_GATEWAY_URL` 后执行 `./start.sh update`。两个示例域名都要替换，网关地址必须与 Relay 地址不同。
3. iPhone 在「设置 → 设备 → 云端 Relay」（部分布局为「连接与设备」）扫码配置，再主动打开「官方唤醒」。需要真机支持 DeviceCheck、有效的普通通知与 VoIP 令牌。首次开启和后续续期都会先核对固定地址，再匿名检查网关就绪状态。预检失败时不会发送推送令牌或新建待撤销授权，前台收取仍可使用。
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
- 若手机无法打开官方唤醒，先排查地址、主 App 和签名环境，再检查 DeviceCheck、通知授权、VoIP 令牌和网关日志的状态码。不要收集完整请求或令牌。若安卓熄屏后不能接听，请另查[安卓心跳和控制连接](../../android-standalone/README.md#自建-relay-与熄屏检查)。
- 下线前让用户关闭「官方唤醒」，核对服务端停止投递。手机提示「重试撤销唤醒」或「重试撤销旧授权」时，应保留原地址的撤销入口。不要通过清空数据库来模拟正常撤销。

## 本地测试

在 `push-relay-worker` 运行 `node --test test/wake-gateway.test.mjs`，再进入 `self-hosted` 执行 `npm ci && npm test`。测试使用临时数据库、生成的测试密钥、模拟 Apple 回执和回环网关，不会发送真实通知。iPhone 侧可在仓库根目录运行 `./iOS/scripts/test-private-relay.sh`，覆盖唤醒授权、网络失败回滚、离线撤销重试和切换中断。
