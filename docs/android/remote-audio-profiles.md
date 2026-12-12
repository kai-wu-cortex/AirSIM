# Android 远端通话音频适配

适用于 Android 0.9.9 构建 155 的共享音频桥。VoWLAN、VoBLE 和云端复用这套策略。网络侧仍使用 8 kHz 单声道 PCM16，每 20 ms 对应 320 字节。iPhone 和 Relay 无需随采样率变化调整。

## 职责与扩展位置

| 环节 | 实现 | 约束 |
| --- | --- | --- |
| 通话归属 | AirSIMInCallService、RemoteAudioSessionRegistry | 仅在单通话、身份匹配且媒体就绪时请求静音。只在安卓本机使用电话时保持原样 |
| 偏好与机型 | LocalOutputMuteController | 只在这里选择默认输出策略。用户手动选择优先，提示模式独立 |
| 本机输出执行 | PrivilegedBridgeCoordinator、ShizukuBridgeUserService、LocalAudioIsolationController | Shizuku 和 Root 使用相同策略。持有 PCM 控制权且系统进入通话模式才应用远端音量策略 |
| 崩溃恢复 | IsolationRecoveryJournal、IsolationLease | 修改前保存快照，恢复失败保留快照。心跳失效 20 秒后尝试恢复，同次开机可恢复中断的操作 |
| 采集与回放 | TelephonyDownlinkProfile、PCMPlaybackProfile | 为每次媒体会话确定格式。新机型先检查端口和格式，单独保留已知厂商路由约束 |
| 数据转换 | PCMDownlinkConverter、PCMPlaybackConverter | 每次会话独立持有滤波与插值状态，按实际读取长度推进。设备格式不进入网络协议 |
| 诊断 | PCMHealthEvidence、AudioWatchdogSnapshot、CallDiagnosticFlow | 仅传递白名单标签与统计值。系统回读、数据流动、实际听音分开验收 |

## 安卓本机音量与 iPhone 听音

设置页提供自动适配、保留通话音量、降低本机声音三项。升级后，旧的 quiet 和 isolate 偏好回到自动适配。自动模式在 Google Pixel 6 上保留音量，其余设备使用最低非零档。旧版隔离状态的恢复逻辑仍保留，防止上次通话中断后遗留音量或麦克风设置。

最低非零档可能有声。若 iPhone 下行音量受影响，选择「保留通话音量」。虚拟免提有独立的设置，升级不重置该设置。

## 格式与系统边界

下行优先沿用 8 kHz 的 VOICE_DOWNLINK。常规通话的 8 kHz 缓冲查询失败时，通用路径根据 Telephony Rx 声明尝试 16、24、32 或 48 kHz 单声道 PCM16，绑定通话端口后低通滤波并降采样。接通前的只收音频也要求通话输入端口。Redmi 9 特定配置保留原有严格路由约束。

上行优先使用设备声明且缓冲区有效的通话格式。支持 8、16、24、32、44.1、48 kHz 单声道和双声道。三星专有标签与 Redmi 9 的既有路径继续单独处理。普通设备声明不完整时保留旧的 8 kHz 框架转换能力。新格式创建被拒绝时，仅在 READY 之前尝试旧格式。权限或路由拒绝不会触发格式重试，不用麦克风或扬声器代替通话端口。

[Android 的 VOICE_DOWNLINK 文档](https://developer.android.com/reference/android/media/MediaRecorder.AudioSource#VOICE_DOWNLINK)明确限制通话下行采集权限。Shizuku 授权不保证厂商允许采集、提供发送端口或让听筒音量与下行分离。若厂商没有开放通话路径，可考虑厂商系统集成，或另行验证具备蓝牙免提和网络转发能力的外置设备。后者按 [Bluetooth HFP](https://www.bluetooth.com/specifications/specs/hands-free-profile/) 与安卓手机建立通话音频连接，与当前 VoBLE 传输不同，本构建未实现该硬件方案。

## 虚拟免提实验

Standalone 155 在 Android 13 及以上提供可选的系统通话音频重定向，初始关闭。它复用系统提供的运营商通话下行和上行，手机的蓝牙列表中不会多出耳机。[Android 音频设备选择接口](https://developer.android.com/reference/android/media/AudioManager#setCommunicationDevice(android.media.AudioDeviceInfo))只能选择系统提供的通信设备。[AOSP 通话重定向接口](https://android.googlesource.com/platform/frameworks/base/%2B/refs/heads/master/media/java/android/media/AudioManager.java#9308)要求系统权限 CALL_AUDIO_INTERCEPTION。即使 Shizuku 已授权或设备已 Root，厂商仍可能不支持。

1. 原厂系统先选择「仅 Shizuku」，在「设置 → 远端通话音量与本机声音」点「检测虚拟免提支持情况」。检测仅读取权限和系统能力，不会拨号、开启采集或播放。已经具备 Root 的设备可在空闲时切换到 Root 通道单独测试。实验沿用已有通道选择，不会自动申请 Root。
2. 空闲时开启「虚拟免提 · 系统音频重定向（实验，最低 Android 13）」。较早系统显示禁用的开关。重定向不保证本机无声。
3. 只有唯一一通已接通的远端通话才可申请实验通道。许可只在本机回环连接使用，绑定源端口，3 秒内一次有效。拨号阶段仍沿用原有路径。权限或端点初始化失败时，在通知媒体就绪前释放端点并尝试原 PCM 桥。通话已结束或会话失效时停止，已就绪的媒体不会在通话中热切换。
4. 查看流程 N4 及导出的诊断。pcm_handsfree=active 和 pcm_profile=call_redirect 表示重定向端点已启动，仍需核对 N5 和 N8 并双向听测。permission 表示权限受限，unsupported 表示系统未开放，mode 表示尚未进入运营商通话模式。off 表示本次未尝试重定向。若通话异常，挂断后关闭实验选项，下次恢复原有 PCM 选择。

## 验收与排障

在同一台设备上分别测试 VoWLAN、VoBLE、云端。每条路径都应覆盖远端呼出、来电接听、路由变化、媒体断开、挂断和下一次普通本机电话。记录型号、ROM、特权通道和音量策略。不要在记录中填写电话号码或保存原始音频。

1. 双方轮流讲话，记录安卓听筒与扬声器的实际音量，确认 iPhone 和对方能听清。拨号、接通和保持恢复三个时点分别检查。
2. 查看通话流程 N2 和导出的诊断。检查音量策略与系统回读是否一致。系统回读不能代替听测。
3. 检查 N5 下行和 N8 上行，核对 `pcm_rx_rate`、`pcm_tx_rate`、`pcm_tx_channels`、`pcm_capture_silenced`、`pcm_route` 以及双向字节增量。路由未知和无声应分别记录。
4. 断开媒体或挂断，确认原有音量恢复，外部改变的麦克风状态没有被覆盖。再测试一次无远端参与的电话。
5. 开发回归执行 `./android-standalone/test.sh`。该脚本包含平台替身、合成音频、音频桥构建和 APK 验证，无法确认物理出声。
