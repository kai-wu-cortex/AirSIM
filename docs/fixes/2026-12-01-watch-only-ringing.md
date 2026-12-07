# Watch 响铃但 iPhone 没有 CallKit：排查与重置竞态保护

## 用户反馈与证据范围

- 用户反馈近三小时内偶发只有 Watch 响铃，iPhone 没有 CallKit 来电界面；未给出准确分钟，也未确认锁屏／专注模式状态。
- 只读读取已连接 iPhone Air 的详细诊断与系统崩溃目录。现存记录包含 16:23–16:25 的呼出通话，没有能匹配本次异常的来电 PushKit／CallKit 失败记录；系统目录中没有当天新增的 AirSIM 崩溃。
- 日志未记录事件不等于证明 APNs 未投递、系统没有过滤或 App 没有运行。现有证据不足以确定用户这一次的根因。
- Relay 对 iPhone 和 Watch 使用独立的 VoIP token／APNs 请求，Watch 可以独立收到来电。iPhone 收到 PushKit 后也会先发 Watch 镜像，再异步获得 CallKit 上报结果；已分配 UUID 不代表手机系统界面已成功建立。

## 确认并修复的代码竞态

`providerDidReset` 原先等待 `handler.callKitProviderDidReset()` 后，无条件执行 `resetCurrentCall()`。主线程 actor 在 await 期间可以处理新来电；旧重置收尾会清掉新 UUID、待完成上报和姓名查询，导致后续成功回调因 UUID 不匹配而被忽略。

修复：重置开始时保存 UUID；handler 返回后仅清理同一身份。若已进入新通话，保留其状态。原通话仍正常清理，旧上报回调不能复活已清理的身份。不重报被专注模式过滤的来电、不为未知系统状态伪造新的通话 UUID。

用原提交的生产回调体与修复后的生产方法做对照，注入相同的新来电时序：旧版输出 `CLEARED_NEW_CALL`，新版输出 `PRESERVED_NEW_CALL`。这是代码分支复现，不是用户真机现象的端到端复现。

## 诊断补充

- CallKit 请求、成功、失败、系统过滤均关联通话 UUID。
- Watch 镜像记录同一 UUID 与当时手机上报状态（pending／reported／filtered／failed／not_requested）。
- 记录 Provider 重置开始及保留新通话的收尾。
- 继续遵守既有 Verbose 开关；不记录姓名、电话号码、密钥或媒体地址，不新增永久全量日志。

## 验证

- 最终 iOS 测试构建成功；21 项定向回归通过：3 项 Provider 重置身份测试、8 项姓名更新测试、10 项号码展示测试。
- 新增测试覆盖：重置等待中进入的新来电尚在上报、新来电已成功上报，以及原来电正常清理和迟到回调不复活。
- 生产过滤回调的 macOS 检查 40 条断言通过；平台桩的诊断参数顺序同步到真实接口。
- `git diff --check` 通过。结果包位于 `/Users/kyle/Library/Caches/airsim-watch-only-ring/regression.xcresult`；原始设备日志仅保留在本机缓存，不提交仓库。

本次未部署 Relay、未安装或发布修复包、未拨号或发送短信。用户当前安装版不会因本地源码修改而改变；下一次真机验证需使用包含此修复的安装包并关联同一通话时间。
