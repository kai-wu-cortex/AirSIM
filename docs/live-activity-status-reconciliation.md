# 灵动岛设备状态与重复活动修复

## 设备图标与切换

设置页、拨号页和灵动岛使用相同的厂商图标。可在 iPhone 的「设置 → 连接与设备」中给同型号手机取不同名称。修改名称只影响本机显示，厂商识别仍依据设备上报的信息。

灵动岛紧凑视图和最小视图显示当前设备的标志。展开灵动岛或查看锁屏卡片时，每台设备分别显示标志和连接信息。翻页只改变可见列表，点选另一台设备后才会切换当前标志。未识别的机型使用通用图标。旧版活动缺少厂商信息时，紧凑视图保留连接标识，等待 App 刷新。

验证时可用不同厂商的手机分别检查拨号页和主屏幕上的灵动岛，再翻到不含当前设备的一页，确认标志仍属于当前设备。自动化检查见 [DeviceBrandTests](../iOS/AirSIMTests/DeviceBrandTests.swift) 和 [多设备容量测试](../iOS/scripts/test-device-capacity.sh)。

## 问题与边界

同一设备可能在锁屏显示一张在线卡片、一张离线卡片，或 App 已在线而灵动岛仍离线。代码中存在以下路径：

- Controller 只认领 `Activity.activities.first`，已有句柄后不再检查重复、结束或被移除的活动。
- 更新只比较本地 `lastState`，远程推送改变实际内容后，同样的本地在线快照不会重新写入。
- 多个 `@MainActor` 更新在 `await` 期间仍可交错，主线程不等于异步操作串行。
- 状态页已经展示多设备状态，Relay 却仍可能为来电 push-to-start，或把现有卡片替换成不带设备列表的旧通话内容。
- LocalDeviceDirectory、设备信息和部分云端状态变化未直接触发状态卡刷新。

## 实现

每个 App 保留一个汇总活动，内部列出已配对设备；保留当前有效活动，立即结束其余活动及残留的 ended 卡片。每次同步重新读取系统内容，过期句柄不再阻止前台创建替代活动。普通后台刷新只认领、更新和清理现有活动。用户通过快捷指令明确要求开启时，走下面的续期流程。

ActivityKit 操作串行执行，并合并待处理请求。关闭功能或停止活动会使进行中的旧请求失效；旧离线写入完成后必须继续应用最新在线快照。系统新增活动会触发去重，不依赖下一次网络轮询。

有明确设备快照时，该设备的 VoWLAN / VoBLE / Relay 状态决定在线与否，避免全局状态和设备列表互相矛盾。状态变化只更新内容，不额外轮询 Relay。

新版 iOS 注册携带 `live_activity_presentation: agent_status`。Worker 对此设备停止通过来电、通话归属和通话终态事件创建或改写实时活动；VoIP PushKit、CallKit 与普通通知仍正常投递。旧客户端没有此能力字段时保留旧行为，旧 Agent 重注册不会清除已声明的能力。纯本地注册不携带此云端字段。

## 快捷指令定时续期

[Apple 对每个实时活动设定了 8 小时上限](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)。到期后灵动岛消失，锁屏上可能仍留着已结束的卡片。更新内容或信号过期时间无法重置活动寿命。

1. 在「快捷指令 → 自动化」中选择每天指定时间，添加 AirSIM 的「开启灵动岛」。每天 0 点、6 点、12 点、18 点各运行一次可留出两小时余量。选择「立即运行」，旧系统可关闭「运行前询问」。
2. 只需一个「开启灵动岛」动作。已配置的自动化可继续使用。先关闭会让新活动申请失败时丢失原卡片。
3. 在 AirSIM「设置 → 灵动岛与小组件」查看「上次快捷指令续期」。这里记录最近一次确认新卡片运行的时间。普通刷新、打开 App、申请失败均不会改变它。若要长期关闭，请同时停用这些自动化。

iOS 17 及以上通过 [LiveActivityIntent](https://developer.apple.com/documentation/appintents/liveactivityintent) 在后台请求活动，iOS 16 使用兼容接口。每次显式开启都会申请新 ID，确认运行后再清理旧卡片。系统拒绝创建时保留原来可用的卡片并返回失败。锁屏冷启动可复用运行中的设备状态并重新应用号码和信号隐私设置。没有有效设备状态时等待后续同步，不恢复旧来电或发起通话。

自动化调度和实时活动展示受 iOS 控制。未准时运行、手机关机或系统拒绝启动都可能导致显示中断。续期仅作用于状态卡，保留后台音频、来电、短信及 Relay 原有行为。

执行 `sh iOS/scripts/test-live-activity-shortcuts.sh` 可在 Mac 上模拟 48 小时内重复运行、创建失败、去重与关闭竞争。真机检查时，记录刚启动的时间，在锁屏状态等待已有自动化触发，再核对续期时间有变化且只剩一张卡片。跨过初次启动后的第 8 小时再检查一次。模拟测试无法验证 iOS 实际调度。

## 验证与部署

2026-11-01：合并 PR #19 后，iOS 测试构建成功；30 项定向 XCTest 全部通过（9 项新增活动协调测试、纯本地/Relay 出口测试及既有活动展示回归）；Worker 完整单元测试 68 项通过；`git diff --check` 通过。日志分别为 `/tmp/airsim-liveactivity-build.log`、`/tmp/airsim-liveactivity-tests.log` 和 `/tmp/airsim-liveactivity-worker-tests.log`。本轮未安装真机、未部署 Worker。

- XCTest 覆盖重启去重、结束句柄替换、远程内容覆盖后的纠正、更新乱序、关闭时的在途更新、新增远程活动、设备在线状态和注册字段隔离。
- Worker 测试覆盖没有 update token 时不再 push-to-start、有旧 token 时不覆盖状态卡，同时仍发送 VoIP 和归属通知；旧客户端行为继续回归。
- 早期来电推送与重复卡片的修复需要新版 iOS 和新版 Worker。快捷指令续期只需更新 iOS 客户端。只部署 Worker 不会自动修复旧客户端已存在的重复卡片；客户端需要运行一次进行清理。
- 这不是让 iOS 后台永久执行：App 被挂起且没有新观测时，状态卡只能保留最近同步的设备状态，不能据此声称实时在线。真实锁屏、系统活动恢复与推送仍需真机验收。

真机检查：打开 App 后同一应用只剩一张设备汇总卡；切换 Wi-Fi / Tailscale / 蓝牙后，App 与卡片状态一致；来电和挂断不新增卡片；关闭再开启实时活动不留重复项；杀掉后重新打开仍能认领并更新原活动。测试纯本地时确认没有 Relay 请求。

ActivityKit 生命周期和活动恢复接口依据：[Apple — Displaying live data with Live Activities](https://developer.apple.com/documentation/ActivityKit/displaying-live-data-with-live-activities)。系统不可枚举的历史残影或另一 Bundle ID 的活动不在本 App 可清理的范围内，不能把单元测试结果等同于所有系统锁屏异常均已解决。
