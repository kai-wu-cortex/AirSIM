# 未知 SIM 卡槽显示成 SIM 0／问号

## 已修复

- Android 使用 `slot_index=-1` 表示无法解析物理卡槽，iPhone 本地发送记录、Watch 回复选项及部分 SIM 展示直接加一，错误产生 SIM 0。
- 统一通过 `AndroidSIMSlot.displaySlotTitle` 生成标签：有效物理槽位优先，兼容旧协议的有效 `SIM N` 标签；无法确定时显示 `SIM 未知`，不根据账户 ID、订阅 ID 或数组位置猜卡槽。
- 旧短信中的无效卡槽在展示时归一化；不改原始存储值、消息 ID 或历史消息内容。未知历史标签不用于自动建议短信卡。
- 灵动岛和小组件仅对有效 `SIM N` 显示数字角标，未知卡槽不再显示问号；号码和信号不因此丢弃。
- 共用 iOS 展示适用于 Redmi、MU300 等来源，但不代表设备端缺失的物理卡槽已经恢复。

## Redmi 真机只读核对

2026-12-01，Redmi M2004J19C，Android API 31，已安装 Standalone 0.9.8.27（142）：

- `dumpsys isub` 显示当前活动订阅在零基物理卡槽 1，即 SIM 2。
- 使用既有配对凭据读取 `/v1/health` 成功，AirSIM 实际返回 `slot_index=-1`，标签为运营商名称，证明设备侧映射也有缺失。
- 电话状态和号码权限已授权；当前配置为 Shizuku，服务运行于 root UID。
- 独立 shell 诊断中，正确归属到 shell 包的系统查询可获得该订阅和物理卡槽；未经归属修正的裸 app_process 被系统拒绝。此证据不能直接证明现有 Shizuku 服务的失败原因。
- 本轮没有修改 Android 特权协议，也没有把该卡强制标成 SIM 2。设备侧映射仍需继续核实，不能宣称已解决。MU300 设备端尚未取得同轮原始载荷。
- 未拨号、未发送短信、未更改系统默认 SIM 或配对。临时诊断文件位于 `/data/local/tmp/airsim-sim-probe.dex`；结束时 ADB 再次断开，未能完成清理，后续连接后可删除。

## 验证

- iOS 模拟器构建通过。
- `SIMSignalDisplayTests`、`MinimalSMSAndHangupTests`、`E2ESMSTests` 共 48 项通过，0 失败。
- 新增覆盖负数／越界卡槽、有效物理槽位优先、历史 SIM 0 原值保留、未知角标隐藏。
- 结果包：`/Users/kyle/Library/Caches/airsim-island-selection/sim-label.xcresult`。
- `git diff --check` 通过。本轮未安装、提交或发布。
