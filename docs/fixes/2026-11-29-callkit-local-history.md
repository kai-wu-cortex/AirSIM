# CallKit 通话缺失于 AirSIM 最近通话

## 问题与根因

锁屏/后台通过 CallKit 接听，以及系统联系人/最近通话发起的 AirSIM 呼出，可能只出现在 iPhone 系统通话记录中。`includesCallsInRecents` 负责系统记录，并不会写入 AirSIM 的 `call-history.json`。

原有本地设备通话路由在终态写历史；云端生命周期和 CallKit 的结束回调则直接清理 AppModel/媒体会话。SwiftUI 页面未启动时也没有可补写的 AppModel，因此记录丢失。

## 修复

- CallKit 保存仅含通话身份、方向、号码、来源设备、SIM 和时间的会话快照，在远端结束、系统挂断及 provider reset 清理前写入本地历史。不保存媒体地址、令牌或密钥。
- 系统联系人直接发起的 `CXStartCallAction` 与 App 内发起走同一持久化路径。云端独立 UUID 显式绑定原系统 UUID，晚到旧会话事件不能改写新会话。
- 接通时间来自设备确认的 active/held 状态；点击系统接听只记录已接听动作，不虚构接通时长。未接、已接、呼出和其他端接听分别处理；Dashboard 虚拟来电不写入真实通话历史。
- 接收推送中的可用 SIM 槽位，保留已选云端呼出账户对应的槽位；来源未知时不猜测当前选择的设备。
- 本地历史通过加锁的磁盘事务合并，避免 AppModel 的旧快照覆盖后台记录。按同一设备的精确通话 ID/别名归并，设备历史优先，补充接通/SIM 证据，并迁移已查看标记。
- 写入后通知现有 AppModel 刷新列表；冷启动后直接恢复磁盘。删除旧列表选中的记录也从最新磁盘快照删除，不顺带覆盖后台新记录。

通话控制、路由选择、接听、音频和 PushKit 必须同步上报的顺序未改变；历史记录写入失败不阻断通话收尾。

## 验证

- 修复前，两条实际 iOS XCTest 均复现 CallKit 结束后历史数量为 0。
- 新增回归覆盖：无 AppModel 来电、已接来电及 SIM、系统呼出、不同云端 UUID、晚到旧事件、重复挂断、只点击接听但未确认 active、虚拟来电、跨设备隔离、设备历史覆盖估算记录、损坏文件保护、AppModel 刷新、已查看标记迁移和并发删除。
- 原双设备历史测试改为独立目录并通过持久化入口准备数据，避免读取其他用例的共享历史。
- 新增 13 项 iOS 回归通过。全部单元用例首次执行发现 3 项既有测试失败，修改前代码在同一环境也复现：`testLiveActivityCarriesAllAgentRowsAndMarksSelectedOne`、`testForegroundIdleKeepsCloudDeviceCardWithoutRepeatingRelayQuery`、`testUnboundBluetoothPeersExposeDialDeviceSelectionAndBindOnlyChosenPhone`。第一项保留了旧的每页两台布局断言，另外两项受到共享设备状态影响；本次未修改这些断言。
- 排除上述 3 项后，729 项 iOS 单元测试全部通过（`/tmp/airsim-callkit-history-final.xcresult`）；原代码对照结果在 `/tmp/airsim-callkit-history-baseline.xcresult`。
- CallKit 系统过滤回归 40 项断言通过；PushKit iPhone/Watch 上报与完成回调 26 项检查通过。
- 最终审阅后再跑通话历史、已查看标记、双设备同步和挂断相关定向测试：25 项通过（`/tmp/airsim-callkit-history-targeted-reboot.xcresult`）；测试前一次模拟器安装服务故障，重启测试模拟器后完成。
- 最终 iPhone 签名构建通过（`/tmp/airsim-callkit-history-final-signed.log`），未安装。

## 范围与限制

- 本次未安装或发布，也未实际拨打电话；需要安装后验证锁屏接听、系统联系人 AirSIM 呼出和返回 App 的完整过程。
- 修复对之后产生的通话生效，不读取或导入 iOS 系统电话 App 的历史。
- 旧 Agent 的云端呼出 ID（Relay 的 outgoing-command ID）可能没有对应的 Telecom/模块历史 ID。若两者均收到但缺少可证明的身份关系，会保留两条，不按号码和时间猜测合并。完整去重需要 Agent 提供对应身份。
