# 微信语音接力（tether 实验版）

把已经接通的安卓微信语音转到已配对的 iPhone。默认关闭，每通电话单独开启。微信负责接听与挂断，AirSIM 只处理当前的双向音频。功能不接入通话录音、通话历史、蓝牙或云端，不支持自动接听、后台接力或自动重连。

## 怎么试

1. 两端都安装同一版 tether 测试包。在 Android 13 及以上的 AirSIM Standalone 里，进入「设置 → Shizuku / Root 权限与 PCM 桥」，选择「仅 Shizuku」并授权启动。Shizuku 需使用系统 Shell 身份。仅开启 Root 或虚拟免提不会开启微信接力。
2. 两台手机连接同一 Wi-Fi，在 AirSIM 中完成 VoWLAN 本地配对。iPhone 选中这台安卓设备，打开「设置 → 连接与设备 → 微信语音接力」，等到显示「本地已验证」。如只启用云端，请切到自动或 VoWLAN。
3. 在安卓微信上接通一通语音，告知对方将用另一台设备通话。打开安卓 AirSIM 的「设置 → 远端通话音量与本机声音 → 微信语音接力 · 实验」，点「允许本次通话」。两端都要留在接力页面。
4. 在 iPhone 输入安卓显示的 6 位接力码，点「接到此 iPhone」，按提示允许麦克风。接力码 60 秒内有效，成功后即失效，连续输错三次需重新允许。不要把接力码、配对资料或通话内容发给他人。
5. 测完点「停止接力」，确认微信可以继续在安卓上通话。挂断仍在微信中操作。退出接力或任一端断开后，安卓可能立即恢复出声，注意周围环境。

## 真机验收

| 操作 | 应观察到的结果 |
| --- | --- |
| 对方单独说话 10 秒 | iPhone 有声，下行有信号帧增长。靠近安卓听筒、外放分别确认两处都无声。 |
| 两台手机拉开距离，仅对着 iPhone 说话 | 对方能听清，上行有信号帧增长。 |
| iPhone 点「静音麦克风」，分别在两端说话 | 对方听不到本地声音，下行仍通。解除静音后能继续讲话。 |
| 连续通话至少 1 分钟 | 两端持续有声，无中途回到安卓外放。 |
| 退出该页、切断 Wi-Fi、出现其他通话或在微信挂断 | 接力结束，资源释放，不能凭旧码恢复。请分别验证这些情况。 |

只看帧数无法判断对方能否听清或实体扬声器是否完全无声。需要在目标机型做实际听测。

## 支持边界和排查

- **等待同一 Wi-Fi 连接**。检查选择的设备、本地网络权限和配对状态。仅使用同一私有 IPv4 子网的直接 Wi-Fi 地址，不使用 VPN、远程域名或蜂窝回退。
- **未识别到独占的微信语音通话**。系统必须能识别微信的通话输入、活动的语音输出和同一通话会话。微信只录语音消息、厂商隐藏归属信息、其他通话同时占用音频时都不会接力。
- **未能确认双向音频和静音**。这台设备的系统可能没有向 Shizuku 开放双向音频接口，或未能把输入和所有输出都转到虚拟通道。此时会释放音频并退出。不会降低系统音量来伪装静音。
- **反馈问题**。记录手机型号、系统版本、微信版本、AirSIM 版本、失败环节与两端提示，以及上下行总帧数和有信号帧数即可。请勿附带录音、号码、接力码或聊天截图。

## 开发验证

在仓库根目录运行以下命令。

```sh
./android-standalone/test.sh
iOS/scripts/test-wechat-handoff.sh --unit
iOS/scripts/test-wechat-handoff.sh
ANDROID_SERIAL="<目标测试手机的 adb 序列号>" iOS/scripts/test-wechat-handoff.sh --android-wifi
```

第一项覆盖 Android 归属判断、路由、授权、部分读写、超时与资源回收等。第二项在 Mac 上运行可脱离界面的 XCTest。第三项运行 Swift 与 Java 合成音频互通和 AVFoundation 编码测试。第四项在指定安卓上临时运行测试进程，经局域网发送合成音频，结束后清除测试文件。测试进程使用临时凭据和模拟音频端点，不打开麦克风或微信。两种互通测试都不能替代真机听测。

Android 系统重定向以通信用途匹配音频，参考 [AudioRecord 下行策略](https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/media/java/android/media/AudioRecord.java#L791-L818) 和 [AudioTrack 上行策略](https://github.com/aosp-mirror/platform_frameworks_base/blob/android-16.0.0_r1/media/java/android/media/AudioTrack.java#L1269-L1294)。因此接力前后都核对微信归属及通话会话，发现其他通话或实体路由就停止。部分系统的[旧播放设备字段](https://developer.android.com/reference/android/media/AudioPlaybackConfiguration#getAudioDeviceInfo())为空，需要检查通信用途路由和两个实际音频端点。Android 16 及以上还要检查[多设备输出](https://developer.android.com/reference/android/media/AudioRouting#getRoutedDevices())。
