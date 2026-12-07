# 云端通话已接通但仍显示等待：分离运营商状态与音频握手

## 反馈与证据范围

客户反馈实际接通后 iPhone 仍显示“正在呼叫 · 尚未接通”和“等待接通 · 设备暂未提供运营商语音”。客户手机型号、安装版本、双向声音和对应日志尚未提供。本修复解决代码和回归测试确认的 Standalone 路径缺口，不能据此断言客户个案已验证修复。

## 代码缺口

`StandaloneCloudMediaManager.CloudSession.runPCM` 原先只在 PCM TCP 连接和 `AIRSIMREADY` 握手成功后发送 `active`。Telecom 的 ACTIVE/HOLDING 已发生时，音频桥阻塞或失败仍会延后/丢失该状态。HTTP `/events/call-state` 上报更新 Relay 生命周期和 Live Activity，不向通话媒体 WebSocket 转发；所以 HTTP 成功本身不能修复 App 通话页面状态。

iOS 现有逻辑正确地区分 `answer_ok`、运营商 `active` 与实际音频播放；不能简单把媒体准备回执或首帧当作接通（首帧也可能是接通前运营商语音）。

## 修改

- 收到当前通话 ACTIVE/HOLDING 事件时，在 HTTP 上报前重新检查实际 Telecom 状态，发送有完整 call ID、UUID、generation 的 `active`。
- PCM 轮询也在连接/握手前补报实际状态，恢复丢失的事件。
- 已确认的 answer 重放会重新提供运营商接通事实，支持媒体连接恢复；不额外执行拨号/接听操作。
- 仅已获准启动媒体的当前会话可以上报。关闭会话、旧 Relay generation、其他通话、拨号中、断开中和已挂断状态都不能触发。
- 正常事件/轮询在同一个 socket 上去重。PCM READY 只控制音频泵和早期媒体能力，不再作为发送 `active` 的前置条件。
- 沿用既有协议；Cloudflare 与自托管 ECS 共享同一个 CallMediaSession，均已转发该控制消息，无需本次修改或部署 Relay。

## 验证

- 新测试在修改前失败：`reconnected client must recover carrier ACTIVE without PCM READY`。
- Android phone-control-app JVM 完整测试通过。
- 实际 CloudSession / Gateway 回归通过：未启动 PCM 时 ACTIVE 重放、阻塞握手+HTTP 失败、重复/其他通话事件、终态、旧配置 generation、丢失事件后轮询补报、早期媒体到双工转换。
- Relay 88 个测试通过，包括无 PCM 时精确转发接通状态到媒体所有者、不向 Watch 误转发。
- iOS 云端接听进度 42 个断言通过：接通事实不等于实际本地播放，不消除真实音频失败。
- Standalone APK 构建验证；未自动拨号、发短信或在客户设备上验证。

## 交付与复测

修复主要在安卓 Standalone 主机，需要客户更新安卓 APK 后复测。iPhone 与 Relay 沿用当前协议。若客户使用其他主机实现，须按型号、版本和该次通话两端日志另行定位，不能用此测试代替。

建议客户记录：呼出时间、主机型号/版本、对方接通后 iPhone 状态是否转为通话中、双向声音和挂断是否正常。诊断新增 `standalone_cloud_carrier_active`（脱敏 UUID、是否重放），便于与 PCM 日志分开判断。
