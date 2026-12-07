# 在原有 Standalone 内补齐本机电话与短信

## 纠正范围

独立 `com.airsim.remote` 方案已撤销：Redmi 上的 Remote App 已卸载，`codex/android-native-communications` 分支及 android-native-dec07 工作树已删除，其新增配对/远程短信协议不采用，并已通知相关 MU300 聊天。

本次修改原有 `android-standalone` 应用，包名仍为 `com.airsim.phonecontrol.standalone`。隔离开发工作树 `standalone-phone-sms-dec07/AirSIM`，分支 `codex/standalone-phone-sms`；以 develop 6f397a6 和当时未提交的开发改动为基线。继承的 iOS、SIM 与通知恢复修改不属于本次新增。本轮未提交、推送或合入 develop。

## 新增界面

- 保留状态、调试、设置；原通话页补齐原生拨号盘、删除/长按清空、长按0输入+、现有默认通话卡入口、当前通话入口、最近100条系统通话记录。
- 增加短信页：读取最近500条本机 SMS，按号码分组，日期、未读、新建短信、会话、回复及每次发送的 SIM 选择。
- 原生 View 和 Material 风格圆角/动态强调色；沿用主机暗色背景和既有导航，不引入另一个 App 或 WebView。
- 拨号仍使用 MainActivity 原来的 Telecom 拨号；当前通话仍打开原 CallScreenActivity。没有修改音频所有权、InCallService、CallRepository、Relay、配对或网关协议。
- 短信仍执行原 SMSCommandExecutor；未修改默认短信应用。所选短信 SIM 仅传给这次发送，不修改主机默认通话 SIM。

## 数据与失败处理

系统短信/通话记录只读；不向系统 SMS Provider 写入已读/删除，不改 StandaloneSMSStore、iPhone ACK 或云端队列。Android 非默认短信应用只能读取 SMS Provider，参考 https://developer.android.com/reference/android/provider/Telephony 。

独立 `local_phone_ui` 偏好保存 AirSIM 内已读 ID、最多200条本地发送记录。发送前持久化预留，重复未确认内容120秒内拦截，回执失败/超时/进程退出均不标记成功，不自动补发。确认成功的本地记录与系统已发送副本按号码、内容、时间、可用SIM证据一对一合并，不吞掉两次不同发送。

读取短信复用原 READ_SMS 权限；READ_CALL_LOG 为 Standalone 新增的按需权限。未授权时给出入口，不修改系统角色、不代替用户授权。系统不给出的敏感短信正文不会被伪造。

## 验证

- `android/phone-control-app/test-local-phone.sh`：21项通过，覆盖号码归一化、不同国家和文字发件人隔离、线程/未读、双卡发送去重、一对一合并、发送预留持久化、重启/失败保护、未确认状态、仅标记观察过的消息及写入失败/账本损坏保护。未拨号、未发送短信。
- `android/phone-control-app/test.sh`：原主机完整回归通过。
- `android-standalone/test.sh`：Standalone 回归、构建和默认电话 manifest 检查通过。已把新增本机 UI 数据测试接入后续 Standalone 测试入口。
- Standalone 编译通过；原包名和原默认电话服务入口保留。最后拨号盘等高布局调整也已重新构建并安装。
- Redmi 9（M2004J19C，Android 12 / SDK 31）已以原签名覆盖安装 147 dev；没有卸载主机或清除数据。确认短信列表、新建短信、输入法弹出时编辑框避让和返回原主机导航；独立 Remote 包已不存在。
- Android 16 真机、真实本机拨出/接听和短信送达仍需用户验证。本轮验证不会主动拨号或发送运营商短信。

新增代码为 LocalPhoneData、LocalPhonePanel、LocalPhonePresentation、LocalPhoneStore、LocalPhoneUI、LocalSMSActivity；MainActivity 只接入 Standalone 页面和生命周期，AVF 原通话页继续使用旧实现。
