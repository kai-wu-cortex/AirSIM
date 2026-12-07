# CallKit 来电姓名延迟更新

## 现象与代码证据

用户反馈并澄清：系统来电横幅／全屏只显示号码，挂断后系统最近通话才显示联系人姓名；不是通知中心独立的未接来电通知。

- PushKit 委托及时上报来电后，`ContactFetcher` 的异步匹配结果原来只发送给 Watch，没有调用 iPhone 的 CallKit 信息更新接口。
- `reportIncomingIfNeeded` 对已经请求／成功上报的来电直接返回，后续模块同步拿到的姓名同样无法补到系统来电界面。
- 未带国际区号的远程号码有意使用 generic handle，避免系统按 iPhone 所在地区改写号码；不能以更改 handle 或拨号号码来掩盖联系人更新缺失。
- 系统“最近通话”事后显示姓名并不能证明 AirSIM 获得了通讯录权限，也不能证明来电上报时已提供姓名。本次确认的是源码中的更新缺口，未冒充本次真机日志结论。

## 修复

- 联系人已加载时直接使用本机缓存姓名进行首次上报，不在 PushKit 强制上报之前等待通讯录 I/O。
- 将异步联系人查询统一放入 CallKitController，在首次上报后执行；查询只使用已有通讯录权限，不请求权限弹窗。
- 姓名先于 CallKit 成功回调返回时暂存，成功后再更新；晚于成功回调返回时立即更新同一 UUID。
- 模块同步得到有效姓名时同样更新来电；号码回退、重复状态和 PushKit 重投不清除已有姓名。
- 按 UUID 与号码核对结果，结束／重置取消旧任务；旧通话结果不能改写新通话。
- 系统过滤或上报失败不发送更新、不重报、不增加通知；虚拟通知通话保留原标题，不按电话号码查询。
- 铃响阶段同步更新 Watch 姓名；已接通时不通过 incoming 消息把 Watch 状态降回响铃。
- 不改通话路由、接听、音频、后台保活、真实拨号号码或 Relay 载荷。系统单独的 APNs 未接来电通知扩展没有在本修复中改为共享通讯录缓存。

依据：Apple `CXProvider.reportCall(with:updated:)`（https://developer.apple.com/documentation/callkit/cxprovider/reportcall(with:updated:)）。

## 验证

- 最终 iOS 测试构建成功。
- 新增 `IncomingCallerNameUpdateTests` 8 项通过：立即上报、异步查询先／后完成、模块姓名补全、号码回退与重复事件、PushKit 重投、结束或不同号码隔离、勿扰过滤、虚拟来电标题、隐藏号码姓名与包含号码的联系人名称。
- 原有 `CallKitNumberPresentationTests` 10 项通过，合计 18 项无失败。结果：`/Users/kyle/Library/Caches/airsim-caller-name/name-regression.xcresult`。
- `test-callkit-incoming-filter.sh` 40 条断言通过。生产回调抽取测试的联系人／Watch 平台边界桩同步补齐，没有修改过滤判定或断言。
- 首次新增用例遗漏 `CallRecord` 必需参数，已修正；旧模拟器启动／运行受阻。干净模拟器的一项既有完整音频整合用例停在音频服务，已中断，不计为通过；最终只运行并确认上述 18 项，以及独立过滤脚本。
- `git diff --check` 通过。本次未发布、未安装到真机，已发布的 208 不包含这项修复。

需要 AirSIM 本身具备通讯录访问权限并能匹配号码；冷启动允许先显示号码、随后更新姓名，不能保证系统第一帧就显示姓名。尚未替用户发起真实通话。
