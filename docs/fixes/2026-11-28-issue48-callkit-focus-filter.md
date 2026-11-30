# Issue #48：将系统来电过滤与 CallKit 故障分开处理

## 原因

`CXErrorDomainIncomingCall` 的 `filteredByDoNotDisturb` 是系统按勿扰／专注规则过滤来电，并非来电界面启动失败。原实现将所有错误交给 `callKitDidFail`，并将 `incomingReportFailed` 设为 true：不仅出现通用错误弹窗，下一轮状态同步还可能启用 App 内铃声和来电通知兜底。

多设备的局域网／蓝牙来电在 `AppModel` 中还有独立的 report completion，它也会把同一个错误写入全局弹窗，因此必须同时处理。

## 修复

- 同时匹配错误域与系统枚举，只将勿扰过滤、黑名单过滤识别为系统决策；其他域中相同数字的错误仍按真实故障处理。
- 过滤后仅记录中文诊断，不触发故障弹窗；保留来电已经报告的标记，继续抑制本地铃声与来电通知兜底。
- 保留该通电话的身份和状态，过滤不等于安卓端挂断，也不提前生成结束或未接记录。收到真实结束状态后仍走原有历史保存、去重及状态清理流程。
- 同一通话的本地重复观察直接返回已知结果，不重试系统展示，也不留下未完成的 completion；真正的 PushKit 重投仍按系统要求报告。
- 保留 PushKit 同步报告、一次性完成和 UUID 隔离；旧通话的迟到回调不能覆盖下一通电话。
- 正常获准展示的来电与真正的 CallKit 故障保留原处理。

本次只修改 iPhone 的共用 CallKit／AppModel 路径及回归测试，不修改 Android、Relay 或 Watch 来电策略；无需部署服务器。

## 验证用例

`OtherDeviceCallReminderTests.swift` 新增 `CallKitIncomingFilterTests`，注入系统报告边界、使用生产控制器和 AppModel 验证：

1. 勿扰与黑名单过滤不弹错、不补响铃、不发送挂断，重复本地事件不重试。
2. 未知错误、无权限和其他错误域仍正常报错。
3. 明确结束后清理过滤状态，晚到旧事件不复活，下一通正常来电可展示。
4. 旧回调不能影响另一通电话。
5. 过滤和重复投递仍履行 PushKit 报告及一次性 completion。
6. VoWLAN／VoBLE 的 AppModel 完成回调不弹错；实际结束后保存唯一未接记录，不发送额外接听／挂断。

## 验证结果

- iPhone／Watch 工程 `build-for-testing` 通过，包含上述 6 项新增 XCTest 的编译。
- `sh iOS/scripts/test-callkit-incoming-filter.sh` 通过：抽取生产错误分类、报告回调和铃声抑制代码，覆盖 7 种报告结果、40 项断言。平台错误常量及 Provider 使用替身；完整 XCTest 使用真实 iOS SDK 声明。
- `sh iOS/scripts/test-pushkit-delivery.sh` 通过：26 个 iPhone／Watch 拒绝与错误场景，以及同步报告、一次性 completion 和 UUID 隔离检查。
- 完整 XCTest **尚未执行成功**：现有 iPhone Air 模拟器及本次单独创建的模拟器均发生系统 `Data Migration Failed`，测试 App 未能启动。已删除本次临时模拟器，没有清除原模拟器数据。
- `git diff --check` 通过。

源码修复完成时尚未提交、安装或发布；后续真机安装见下节。系统错误由测试注入，不代表已经完成实体 iPhone 的睡眠专注模式来电验收。

## iPhone 安装（2026-11-28）

用户随后授权安装，已从当前 develop 工作树构建开发签名 0.9.8（206），保留数据覆盖安装到 iPhone Air；设备应用查询确认从 205 更新为 206。主 App、Widget、通知扩展与内嵌 Watch 包构建号一致，深度签名校验通过。首次启动请求遇到临时 CoreDevice XPC 连接错误，重试启动成功。

- 构建日志：`/tmp/airsim-install-206-build.log`（`BUILD SUCCEEDED`）。
- 安装与版本回执：`/tmp/airsim-install-206-device.json`、`/tmp/airsim-install-206-after.json`。
- 启动回执：`/tmp/airsim-install-206-launch-retry.json`。

未卸载或清除应用数据，没有代拨电话、独立安装 Watch、发布 TestFlight 或部署服务器。真实勿扰／专注模式来电仍待手动验收。

## Apple 依据

- [filteredByDoNotDisturb](https://developer.apple.com/documentation/callkit/cxerrorcodeincomingcallerror-swift.struct/filteredbydonotdisturb)
- [filteredByBlockList](https://developer.apple.com/documentation/callkit/cxerrorcodeincomingcallerror-swift.struct/filteredbyblocklist)
- [reportNewIncomingCall](https://developer.apple.com/documentation/callkit/cxprovider/reportnewincomingcall(with:update:completion:))
