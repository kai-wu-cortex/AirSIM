# PR #55 可行性评估

评估日期：2026-11-28（Asia/Shanghai）。

- PR：https://github.com/kai-wu-cortex/AirSIM/pull/55
- 审查提交：`45525c6c1d96f04a850cd85202027e0b1cc52cdd`。
- 当前 develop：`5e5af4bc2edfa8bfd66d7c742752dc38f5a73651`；远端查询一致。
- 范围：18 个 Android 文件，313 行新增、18 行删除；没有 iOS、Watch、Relay 或 MU300 Agent 改动。
- 结论：方向可行，适合修复后以默认关闭的实验选项整合；不建议原样合并并对 RMX3888 自动启用。

## 价值与边界

新增 `isolate_local`，在唯一且已认证的远端通话拥有就绪 PCM、系统通话进入 active/held 后，静音本机麦克风，并将原生听筒、扬声器的通话输出索引归零。沿用现有 Root/Shizuku 协调器，可覆盖使用该 Android PCM 桥的 VoWLAN、VoBLE、云端媒体。

已有代码具备“保留音量”“最低非零音量”、远端媒体所有权、输出恢复和看门狗，本 PR 的增量是麦克风与原生输出的组合隔离；不需要重写路由或媒体协议。旧 `CallOutputPolicyMute` / `SystemCallOutputPolicy` 已提供按输出设备控制索引，本 PR 复用了它们。

没有直接调整框架通话流音量或 PCM 增益，不等于所有厂商的远端音频一定不受影响。`AudioManager.setMicrophoneMute()` 是系统级麦克风状态，AOSP 将其传到音频 HAL；实际蜂窝注入和采集是否独立仍取决于厂商实现。参考 [Android AudioManager 文档](https://developer.android.com/reference/android/media/AudioManager#setMicrophoneMute(boolean))、[AOSP AudioService](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/main/services/core/java/com/android/server/audio/AudioService.java)、[AOSP AudioFlinger](https://android.googlesource.com/platform/frameworks/av/+/refs/heads/main/services/audioflinger/AudioFlinger.cpp)。

该策略不在呼出尚未接通时启用，也主动跳过现有输出尾音窗口。这不等于删除远端早期媒体，但不能承诺未接通提示音和挂断尾音期间安卓本机也静音；真机验收必须单独覆盖。MU300/U30 Air 使用其他 Agent，本 PR 不适用于它们。

## 合入前的问题

### P1：退出服务时恢复失败，会丢失后续恢复机会

新增 `LocalAudioIsolationController.java:50–67` 保留失败后的快照，但实际服务 `ShizukuBridgeUserService.shutdown():595–613` 只恢复一次，失败后仍关闭 `audioOperations`。`shuttingDown` 已置位，第二次 shutdown 会提前返回；显式恢复则遇到已关闭的线程池。

使用 PR 编译的真实服务类、合成 AudioManager 注入一次“恢复麦克风失败”后复现：

```text
after shutdown with transient restore failure: mic_muted=true
after fault cleared and shutdown retried: mic_muted=true
explicit restore after shutdown: RejectedExecutionException
CONFIRMED: service teardown closes recovery while microphone is still muted
```

这不是模拟真实音频质量，而是验证服务生命周期与恢复状态机。旧策略已有一次性退出清理的限制，新策略将影响扩大到系统麦克风，因此不能只以 controller 单独重试成功作为退出路径安全的依据。

此外，Shizuku 服务以 `.daemon(true)` 运行，恢复依赖 App 发出的命令；没有与新增隔离状态绑定的客户端存活租约。App 被杀时不能保证执行 InCallService 的 onDestroy。Root 有 owner monitor，不应将 Root 的保护推定为 Shizuku 同样具备。该异常退出场景尚未真机验证。

建议：隔离状态有明确的通话/客户端所有权与到期恢复；有界恢复重试完成前不能直接销毁唯一恢复执行器；覆盖部分失败、超时后迟到写入、客户端退出、服务重启，并提供可恢复的原始状态记录。恢复时不能无条件解除其他来源的麦克风静音。

### P2：自动启用范围超过已有验证

`LocalOutputMuteController.java:12–15` 仅按 `realme + RMX3888` 自动启用，不检查系统/固件或能力。PR 自述仅在该型号 Android 16 上做过底层短时实验，集成 APK 的自动接听、媒体断开与挂断恢复尚未完成端到端验收。

建议先保持现有自动策略，增加明确标为实验性的手动选项。经过完整生命周期和固件范围验证后再决定自动适配；不能把索引回读成功视为双向声音正常。其他型号保持既有行为。

### P3：测试脚本执行权限丢失

`android/phone-control-app/test.sh` 从 `100755` 变为 `100644`，README 所写的直接执行方式返回 `permission denied`（退出码 126）。`sh test.sh` 可以运行。合入时恢复可执行位，保留可移植 mktemp 修改即可。

## 合并与验证结果

- `git merge-tree --write-tree HEAD origin/review-pr55` 成功，合并树 `b7ccfc032e78f6ec7d96a3ea8f03ada0066f7a24`，无文本冲突。
- 与当前 201 安装版未提交修改的文件交集为空；当前修改集中在 iPhone/Watch，不需要覆盖它们。
- PR 旧基线不包含 #54 后续改动；应正常三方合并或挑选，不应以 PR 分支整棵树替换当前 develop。
- 检查时未查到该 head 的 PR 工作流运行。
- 隔离临时目录运行原始 PR 的 `sh android/phone-control-app/test.sh`：首轮在新增特权服务测试中遇到 250ms TimeoutException；该单项随后连续 5 次通过；第二轮完整脚本退出码 0。不能据此把首次超时认定为真机必现故障。
- 新增 controller、22 个生命周期场景、特权服务策略测试均在完整复跑中通过。
- 额外退出恢复故障注入稳定复现上述 P1，现有 PR 测试没有覆盖这个服务退出场景。
- PR 差异空白检查通过。未构建/安装新的 Android APK，没有拨号、发短信或更改真机音频设置。

## 建议整合顺序

1. 先修复退出/孤立进程恢复，补真实服务边界的异常测试，恢复脚本权限。
2. 整合 controller、策略透传、诊断和手动实验入口；保留现有默认设置及用户显式选择。
3. 在 RMX3888 上验收 VoWLAN、VoBLE、云端的呼入/呼出、早期媒体、双向音频、挂断恢复、媒体丢失和 App/服务退出，再回归三星/红米的原策略。
4. 验收通过后才考虑精确到系统/固件范围的自动选择；不扩展到整个 realme 品牌或所有机型。

本次仅评估并保存本地报告，未修改产品代码、合并、提交、推送或向 PR 发布评论。

本机复核证据：

- 原始 PR 源码：`/tmp/airsim-pr55-review-45525c6/android/phone-control-app`
- 首轮完整测试：`/tmp/airsim-pr55-tests-20261128.log`
- 第二轮完整测试：`/tmp/airsim-pr55-tests-repeat-20261128.log`
- 单项复跑：`/tmp/airsim-pr55-policy-retest-1.log` 至 `-5.log`
- 退出恢复探针源码：`/tmp/airsim-pr55-shutdown-probe/com/airsim/phonecontrol/IsolationShutdownProbe.java`
- 退出恢复探针输出：`/tmp/airsim-pr55-shutdown-probe.log`
