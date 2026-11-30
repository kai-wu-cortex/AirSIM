# 离开蓝牙范围后必须重新配对

用户报告出门回来后 VoBLE 不能自动恢复，需要重新配对。此次未接入安卓真机；以下为代码路径和故障注入测试确认的问题，不代表已经复现用户设备上的每次断线。

## 已确认原因

1. **配对密钥轮换不是双方同步提交。** `VoBLEPairingManager.confirmReconnect` 原来立即覆盖安卓持久密钥，iPhone 仅在收到并验证 `ready` 后保存。丢失这条 GATT 确认会导致两端使用不同密钥。新增测试在原代码上重现 `reconnect authentication failed`，即使安卓重启也无法恢复。
2. **断线事件丢失重试。** 正常断开进入 `scanning`，而旧重试策略仅接受 `stopped/failed`；失败紧接着变为扫描时，异步 UI 订阅还可能跳过失败态。两项真实 Hub 测试在修改前均失败。
3. **恢复预算永久耗尽。** 缓存目标重试最多五次；未知蓝牙地址最多探测三个，失败地址永不再试。长时间离开或一次短暂握手失败会阻断之后恢复。
4. **Keychain 更新存在删除窗口。** iPhone 先删除再添加密钥，写入失败会丢失原记录。

## 修改

- 安卓在同一次持久化事务中保存新密钥及本轮已证明持有的旧密钥。连续丢失确认时保留的是手机实际持有的密钥，不是另一把未收到的中间密钥。
- 收到通过当前密钥和防重放检查的控制消息后，清除旧密钥。旧密钥仅用于重连验证，不用于通话控制或音频认证；忘记设备同时删除两把密钥。
- 当前密钥仍使用原存储格式；额外恢复记录绑定当前密钥。旧版本覆盖当前密钥后，过时的恢复记录不再有效。
- 新地址发现可携带额外的旧密钥证明。iPhone 必须验证相同设备身份、当前挑战、临时公钥和随机数，不以设备名/RSSI 作为身份，也不跳过安全码的新配对流程。
- iPhone 同步处理断线事件；持续采用有上限的退避，不再在第五次停止。新地址每分钟最多探测三个，同一失败地址冷却后可重试；失败的临时会话及时释放。
- 重试不会重新启动正在连接、发现服务、认证或已就绪的会话；通话/音频运行期间延后额外重连工作。保持现有 CoreBluetooth 自动重连和通话音频实现。
- iPhone Keychain 使用 `SecItemUpdate` 更新已有记录，仅在不存在时添加；失败不主动删除原记录。

## 验证

- 修改前：安卓丢失确认测试失败；iOS 两项断线重试测试失败。
- 安卓 `test.sh` 全部通过，包含新加入的 `test-voble-reconnect.sh`；APK 构建通过。
- iOS 第一轮蓝牙定向测试 42 项通过；地址恢复密码学、来电恢复、音频/早期音频脚本通过；签名设备构建通过。
- 最终源码的 iOS 回归执行 737 项：734 通过、3 项 `LocalDeviceDirectoryTests` 失败（一次临时目录不存在、两次 `notPaired`）；该轮全部 43 项蓝牙测试通过，包括新增的 8 项。全量结果没有标记为通过。
- 全量执行沿用此前已经验证失败的 3 项排除：`testLiveActivityCarriesAllAgentRowsAndMarksSelectedOne`、`testForegroundIdleKeepsCloudDeviceCardWithoutRepeatingRelayQuery`、`testUnboundBluetoothPeersExposeDialDeviceSelectionAndBindOnlyChosenPhone`。它们没有计入本轮 737 项。
- 第一轮全量还遇到一次 `testPushedVoWLANRemoteEndClosesOriginalSystemCall` 的 2 秒等待超时，最终全量中该项通过；直接访问 Keychain 的新测试在无签名模拟器报告 `-34018`，已改为对真实 Store 注入系统写入边界，明确覆盖更新失败保留旧数据，而非跳过该测试。
- 日志/结果：`/tmp/airsim-voble-return-verified.xcresult`、`/tmp/airsim-voble-android-final-tests.log`、`/tmp/airsim-voble-return-verified-signed.log`。音频脚本未连接真机、未采集或播放用户通话。
- 同一最终源码定向复核：43 项蓝牙测试 + 上述 4 项曾失败/超时的局域网通话测试，共 **47 项全部通过**，结果 `/tmp/airsim-voble-return-focused.xcresult`。单独通过不掩盖全量运行中的测试波动，未修改这些局域网测试来绕过失败。

## 使用与限制

- 完整修复需更新 iPhone 和安卓两端。仅更新 iPhone 无法修复旧安卓提前覆盖密钥的问题；旧 iPhone 在缓存地址重连可受益于安卓修复，但新地址的额外证明需要新版 iPhone。
- 旧版本已经覆盖且丢失的密钥无法从代码恢复；若当前两端已经不一致，升级后仍可能需要最后一次显式重新配对。无需为正常断线主动清除系统蓝牙绑定。
- 未进行真实拨号/短信操作，未完成外出返回及长时间锁屏的无线实测。后台能否及时执行仍受 iOS 调度、安卓服务存活和蓝牙广播状态影响。
- 未改 Relay、VoWLAN/Tailscale 恢复或现有音频协议。工作区其他既有改动保留。

本次修改前源码备份：`/tmp/airsim-voble-return-before/`；任务独立差异：`/tmp/airsim-voble-return-task.patch`。

## iPhone 安装记录

2026-11-29 按用户要求，将当前工作区构建为 **0.9.8（207）** 并覆盖安装到 iPhone Air。设备查询确认从 206 更新到 207，启动成功；只读检查确认既有通话历史、短信、联系人及已读状态文件仍存在，未读取短信正文，也未卸载或清空数据。包含此前工作区的通话记录、通话中查看短信和局域网/Tailscale 恢复修复。安卓尚未安装，本次密钥轮换修复仍需安卓侧同步升级。安装与版本检查结果位于 `/tmp/airsim-install-207-*.json`。

## 2026-12-01 安卓安装记录

- 用户要求更新 Redmi 和三星。从当前源码重新构建 Standalone Debug **0.9.8.27（142）**，包名 `com.airsim.phonecontrol.standalone`。重连凭据专项测试、APK Shizuku 集成检查通过。
- 三星 SM-F766U：核对旧包签名一致、设备无通话后，用 `adb install -r` 从 **0.9.8.25（140）** 更新到 142；返回 Success，MainActivity 启动 Status ok、进程存在。首次安装时间与 appId 保持不变，未卸载、清除数据或删除配对。并存的旧 Phone Bridge 包未改动。
- Redmi 9（M2004J19C）随后通过无线调试连接：确认签名一致、设备无通话后，同样用 `adb install -r` 从 **0.9.8.25（140）** 更新到 **0.9.8.27（142）**。安装 Success、MainActivity 启动 Status ok、进程存在，首次安装时间与 userId 保持不变，未卸载、清除数据或删除配对。两台设备使用同一份最新源码安装包。
- 安装包、签名核对基础包、构建／专项测试日志和安装记录保存在 `/Users/kyle/Library/Caches/airsim-android-install-20261201/`，结构化报告为 `install-report.json`。
- 本次未拨号、发送短信，也未更新 iPhone 或 Relay。
