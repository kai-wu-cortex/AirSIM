# AirSIM Android 通话音频桥

早期候选 `0.9.8.1（94）` 增加了启动失败的资源释放和错误分阶段记录。相关华为机型的历史排查见[诊断与安全边界](../../docs/android-pcm-startup-failures.md)。

推荐的 [Android Standalone APK](../../android-standalone/README.md) 不依赖 AVF。只有使用旧 AVF 兼容模式时，才按[AVF 安装与无损排障指南](../../docs/AVF_INSTALL_GUIDE.md)分别验证 `8575`、`8576` 和控制令牌；PCM 桥待启动不等于 Debian 包损坏，也不应通过清除 AVF 数据处理。

该组件运行在 Android 的 Shizuku `UserService` 中，以 shell UID 访问系统通话音频，并向 AirSIM 控制 App 的内置 Agent 或旧 AVF Agent 提供双向 PCM。

## 云端通话排查

使用 [Docker 自建 Relay](../../push-relay-worker/self-hosted/PRIVATE-RELAY.md) 或完整 Relay 时，安卓仍通过本机 PCM 桥处理蜂窝通话。不要把桥端口开放到公网。可选官方唤醒只负责通知 iPhone。

1. 在「设置 → 音频与权限 → 音频桥」确认权限通道和 PCM 状态。让 iPhone 选择「云端」，避免同网时走本地链路。
2. 在「调试」查看[当前通话或上一通](../../docs/android-agent-audio-detection.md)。N4 未握手时先核对控制与媒体连接。N5/N6 检查安卓到 iPhone 的下行，N7/N8 检查 iPhone 到安卓的上行。
3. 用测试号码双向说话，确认两边实际听音和挂断。只有一侧无声时保留脱敏节点结果，并按下文检查相应的音频输入或输出。

## Standalone 多机型音频适配

[设置、诊断与双机验证](ADAPTIVE_AUDIO.md) 介绍自动选路、厂商通话静音和本机适配记忆。新选路仅用于 Standalone 在本机建立的双向 PCM 会话。下文列出原有的基础格式和兼容模式。

## 音频方向

- 下行：`AudioRecord.VOICE_DOWNLINK` → Agent / Relay → iPhone 或 Apple Watch
- 上行：iPhone 或 Apple Watch 麦克风 → Agent / Relay → `USAGE_VOICE_COMMUNICATION` 与三星 `VOICE_TX`
- 格式：8 kHz、单声道、PCM16LE、每帧 320 字节
- 握手：`AIRSIMPCM1\n` / `AIRSIMREADY`

音频桥不保存 PCM。JSONL 日志仅包含生命周期、路由、帧数、字节数、峰值与错误信息。

## 构建与测试

```sh
./android/phone-audio-bridge/build.sh
```

构建会同时运行 JVM 单元测试，并输出：

```text
android/phone-audio-bridge/build/airsim-phone-audio-bridge.jar
```

## 三星设备运行（仅 AVF 兼容模式）

音频桥必须绑定 Android AVF 私网接口。每次 AVF 启动后先解析当前地址：

```sh
adb -s DEVICE shell 'ip -o -4 addr show avf_tap_fixed'
ssh -p 2222 droid@127.0.0.1 'ip route'
```

启动和检查：

```sh
ADB=/path/to/adb ADB_SERIAL=DEVICE LISTEN_HOST=AVF_ANDROID_IP \
  ./android/phone-audio-bridge/run-device-bridge.sh start
ADB=/path/to/adb ADB_SERIAL=DEVICE \
  ./android/phone-audio-bridge/run-device-bridge.sh status
ADB=/path/to/adb ADB_SERIAL=DEVICE \
  ./android/phone-audio-bridge/run-device-bridge.sh logs
```

Runner 会拒绝通配地址、外部 Wi-Fi、热点、蜂窝和其他非 AVF 私网接口。

## Agent 配置

systemd 环境示例：

```ini
[Service]
Environment=AIRSIM_VOICE_BACKEND=samsung_android
Environment=AIRSIM_SAMSUNG_PCM_ADDRESS=AVF_ANDROID_IP:7580
```

启动前可执行握手探针：

```sh
AIRSIM_RUNTIME_PROFILE=android-avf \
AIRSIM_VOICE_BACKEND=samsung_android \
AIRSIM_SAMSUNG_PCM_ADDRESS=AVF_ANDROID_IP:7580 \
/usr/local/bin/airsim-agent --startup-probe voice-backend
```

## 运行边界

- 仅允许一个已认证客户端占用当前通话的 PCM 会话。
- 通话结束、热点变化或任一方向断开时立即关闭双向流。
- Android 可能回收 shell 进程；控制 App 的 Shizuku 管理器负责检测并重启服务。
- 真实双向语音必须与 Android Telecom 控制面、AVF Agent 和 iOS/watchOS 客户端联合验证。
