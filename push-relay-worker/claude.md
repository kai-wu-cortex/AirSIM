# Claude：AirSIM Relay 安全部署指南

## 先区分扫码版和完整部署

收到 iPhone「AI 一键部署自建 Relay」或[默认提示词](self-hosted/DEPLOY-PROMPT.txt)的部署请求后，请在用户已授权的目标服务器上执行并验证。缺少权限、目标不清或已有服务冲突时集中询问，不要索取密码、私钥或邀请码。使用[扫码版指南](self-hosted/PRIVATE-RELAY.md)，先核对 [`start.sh`](self-hosted/start.sh)、Compose 文件及手机端对应提交。这个路径无需 Wrangler、`APNS_P8` 或 `DASHBOARD_TOKEN`。

1. 在已获授权的服务器核对目标、磁盘、端口、域名或公网 IPv4、主 App 标识和已有实例。按独立目录、项目名、数据卷和端口分隔测试与生产。保留已有服务与配置。匹配且健康的实例直接复用。自签构建使用 App 提示词带入的主标识。
2. 在 `push-relay-worker/self-hosted` 选择内置 HTTPS 或 `--external`。用非交互命令启动（标准输出重定向到 `/dev/null`），以免在对话或日志里留下邀请码。自定义 `AIRSIM_PRIVATE_PROJECT` 时每次操作都要指定同一项目。仅在用户明确提供时配置唤醒网关，核对 `WAKE_GATEWAY_URL` 与 iPhone 选择的官方或自定义网关一致。仅部署用户的扫码版 Relay。官方普通 Relay 与唤醒可以共用 443。访问网关 `/v1/wake/healthz`，仅在 404 或 405 时兼容旧版 `/healthz`，核对 `airsim-wake`。不要根据中继地址推断网关，或向用户索取 Apple 私钥。默认关闭[官方唤醒](wake-gateway/README.md)。
3. 验证 `./start.sh status`、证书、`/healthz` 的 `capabilities.private_relay`、`origin`、`private_bundle_id`、`wake_gateway` 以及 WSS。用户在自己的可信终端运行 `./start.sh pair`，5 分钟内用 iPhone 扫码，同网同步到 Android Standalone。若无法私密展示，只返回一条能在用户终端执行的命令，带上正确的目录、项目名和 `./start.sh pair`。请勿回传二维码或邀请链接。
4. 区分已验证、失败和待真机验证。按[验收表](self-hosted/PRIVATE-RELAY.md#真机验收)核对双方听音、短信、熄屏和锁屏结果。更换扫码版时，先补收旧短信，在 iPhone「服务器配置 → 更换自建 Relay」扫码。部分安卓未确认时可继续更换或退回。回到普通 Relay 时先在 iPhone 恢复原配置，再按需 `./start.sh stop`，保留配置及卷。

自管 APNs 的 VPS 使用 [ECS 完整版](self-hosted/README.md)。以下 Wrangler 流程仅用于 [Cloudflare 完整版](README.md)。

## Cloudflare 部署准备

协助部署前，依次阅读 `README.md`、`wrangler.example.toml`、`package.json`、`src/index.mjs`、`src/status-store.mjs` 和 `src/dashboard.mjs`。源码是接口事实来源；不能用旧 DJOneHub 配置、其他 AirSIM 环境资源或记忆中的 Wrangler 行为代替核对。

历史兼容基线（2026-10-12）为 Apps `v0.9.6`、AVF Agent `v0.4.6`（Debian `0.4.6-1`）与 Relay 协议 `0.2.1`。维护者地址是 `https://airsim-push.remotepilot.site`；`https://push.remotepilot.site` 仅属于 DJOneHub。

AirSIM 必须使用独立于 DJOneHub 的 Worker、KV、Durable Objects、Dashboard token 和 hostname。本项目维护者使用 `https://airsim-push.remotepilot.site`；不得让 AirSIM 接管 DJOneHub 的 `https://push.remotepilot.site`。

维护者部署截至 2026-10-08 已验证 `/healthz`、Dashboard 匿名 `401` 和正确 Bearer token `200`；检查时尚无 AirSIM 设备注册。不能据此宣称真实 APNs、Agent 心跳、命令或云端 PCM 已验收。

## 必须遵守

1. 先确认 Cloudflare account/zone、目标 hostname、Apple Team ID/Key ID、操作者自己的主 Bundle ID，以及 sandbox 或 production 环境。
2. `com.example.airsim` 仅为源码仓库占位符。部署者必须用自己的 Apple Developer Team 重签主 App、Watch、Live Activity 与 Notification Service Extension，并同步 Relay `ALLOWED_BUNDLE_ID`。
3. App 签名证书/profile 与 Relay 的 APNs `.p8` 是两组不同凭据；CallKit 没有独立服务端证书。
4. `APNS_P8` 与 `DASHBOARD_TOKEN` 是必需 Worker Secret。`[secrets].required` 只声明名称，绝不能把真实值写入 TOML 或 `[vars]`。
5. `DASHBOARD_TOKEN` 是 AirSIM Dashboard Bearer token，不是 Cloudflare API token。
6. 不索取、不显示 `.p8`、Dashboard token、Cloudflare API token、设备 Secret 或 APNs token。让操作者在本地提示或 CI Secret Store 输入。
7. 每个环境创建独立 `DEVICES` KV；保留 `MEDIA`、`STATUS`、`COMMANDS` binding 和全部 migration tag。
8. 已在线 hostname 必须先只读检查 DNS、Custom Domain 和 route，不能直接覆盖。
9. Wrangler 不注册单台设备。已签名 App 通过 `/v1/devices/register` 自注册；禁止静态设备表和手工写 KV。
10. `wrangler secret put` 会创建并立即部署新 version，必须按生产变更对待。

## 推荐流程

```sh
cd push-relay-worker
npm ci
npm test
npm run check
npx wrangler whoami
cp wrangler.example.toml wrangler.toml
```

获得创建资源授权后：

```sh
npx wrangler kv namespace create DEVICES
npx wrangler deploy --dry-run --config wrangler.toml
```

必须确认 `wrangler.toml` 不再包含 `REPLACE_WITH_`、`com.example.airsim` 或错误域名。交互式添加 Secret：

```sh
npx wrangler secret put APNS_P8 --config wrangler.toml
npx wrangler secret put DASHBOARD_TOKEN --config wrangler.toml
npx wrangler secret list --config wrangler.toml
```

首次部署或 CI 可将两个值放入受保护且已被 Git 忽略的临时 `.env.production`，然后原子上传：

```sh
npx wrangler deploy \
  --config wrangler.toml \
  --secrets-file .env.production
```

使用 `--secrets-file` 时，文件必须由 Secret Store 动态创建、任务结束后销毁且不得进入缓存。渐进式部署使用 `wrangler versions secret put` 和 versions deploy。

只有在操作者核对 dry-run 并明确要求上线后，才执行实际部署。随后检查 `/healthz`、Dashboard Bearer 鉴权、App 自动注册，以及真实 sandbox/production PushKit → CallKit 来电。报告必须列出未验证项，不能把“Worker 部署成功”等同于“真机推送成功”。

失败时优先回滚 Worker version并保留 KV/DO。不得删除 migration、重建设备库、切换 APNs 环境或覆盖域名来掩盖错误。
