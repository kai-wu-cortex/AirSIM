# 重复通知与 SIM 选择弹窗修复

## 代码结论

同一设备保存多个端点不应直接创建多条通知；端点是连接候选。多路上报仍须按设备身份和事件身份去重。本轮没有客户现场日志，因此不声称确认了客户设备上的每一次重复。

发现的确定性缺口：

- Relay 在 iPhone VoIP 推送成功后仍发送普通来电 mirror，形成 CallKit 与普通通知两个提醒入口。
- 短信本地两秒兜底仅查询 App 的收件台账。系统可在 App 挂起时展示 APNs，而不运行收件回调，导致台账未更新、本地重复补发。
- Notification Service Extension 原先只解密短信；迟到推送不会收敛已经展示的本地通知。明文短信没有 mutable-content，不能进入扩展处理。
- 号码选择弹窗在系统 popover 内又对 rows 施加 glassEffect，造成嵌套材质。

## 改动

- Relay 成功发送 iPhone VoIP 后不再发送普通来电 mirror；重试亦遵循此规则。没有 iPhone token 或 APNs 拒绝时保留普通通知兜底；Watch 推送不替代 iPhone 兜底。
- 保留短信两秒兜底，补发前查询系统 deliveredNotifications。不能只凭全局云端开关删除兜底，否则混合本地设备或失效推送可能漏提醒。
- 前台展示与后台接收分开记账，防止先收到后台回调就错误吞掉第一次前台展示；已响过的本地通知由云端静默替换；重复前台 APNs 不再提醒。
- 扩展按 agent_id + delivery_id（兼容旧版本本地通知 hash）移除旧副本；迟到 APNs 使用 passive 且无 sound。不同设备或不同交付 ID 不按短信正文合并。
- 明文及加密短信均进入通知扩展。扩展到期时返回当前内容，防止异步回调与超时重复完成。
- SIM 选择只保留系统 popover 的背景与形状，移除 rows 的第二层玻璃；不修改 SIM 选择和拨号动作。

Apple 对 passive 的定义：进入通知列表，不点亮屏幕、不播放声音：
https://developer.apple.com/documentation/usernotifications/unnotificationinterruptionlevel

## 验证

- `sh iOS/scripts/test-notification-ownership.sh`：27 条生产协调器、通知器、扩展与共享身份匹配检查通过（仅替换平台边界）。
- `sh iOS/scripts/test-sms-identity.sh`：70 条通过。
- `sh iOS/scripts/test-callkit-incoming-filter.sh`：7 类生产上报结果、40 条断言通过。
- `npm test`（Relay）：92 项通过，新增正常 VoIP、缺 token、拒绝与重试，以及多端点重复 SMS / 不同消息隔离场景。
- 自托管 Relay：5 项通过。独立工作树最初缺少 ws/workerd 依赖，安装锁定依赖后重跑；全部断言通过后测试 workerd 子进程未自行退出，终止该测试进程后测试命令退出 0。未操作生产进程。
- iOS Debug / Simulator 完整构建成功，包含通知扩展、Watch 与小组件。
- 未使用客户设备复现，也没有拨号或发短信。模拟器构建不能代替实机 APNs 与玻璃外观验收。

## 生效范围

本次代码尚未发布到 TestFlight / App Store，亦未部署到 Cloudflare 或 ECS。已提交审核的 0.9.9（215）不包含这次修复。完整生效需要新版 iOS 与实际使用的 Relay 同步更新。Android Agent 无修改。
