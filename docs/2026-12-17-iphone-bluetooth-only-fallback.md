# iPhone AirSIM 蓝牙兜底需求：无 VoWLAN、无互联网

日期：2026-12-17  
状态：给 AirSIM iPhone 开发者的需求反馈，U30 侧无法单独实现

## 需求

希望在没有 Wi-Fi/VoWLAN、iPhone 也没有蜂窝互联网的情况下，仍然可以通过
U30 的蓝牙连接收到 AirSIM 来电/云通知，并在 iPhone 上通过蓝牙接听，保证
AirSIM 通话功能可用。

目标场景：

- U30 有蜂窝网络，AirSIM agent 正常运行；
- iPhone 与 U30 已建立 BLE 连接（VoBLE 已配对）；
- iPhone 关闭 Wi-Fi，也没有蜂窝数据；
- 需要收到 U30 侧的 AirSIM 来电/云通知，展示来电，并能接听、挂断和传输音频；
- 通话结束回到蓝牙备用模式。

## iOS 侧限制

U30 已经可以把蓝牙 PAN（NAP/BNEP）提供给 Android 手机，Android 连接后可以
使用 U30 的互联网。但是 iPhone 不能按同样方式使用这个蓝牙网络：

- iOS 没有面向普通用户的“加入外部蓝牙 NAP”入口。Apple 的 PAN 支持主要用于
  iPhone 作为 Personal Hotspot 提供方，以及特定游戏/设备场景。
- `CoreBluetooth` 不提供 PAN Profile，第三方 App 不能扫描或加入蓝牙 NAP。
- 因此，U30 即使提供标准蓝牙 NAP，也不能给 iPhone 系统提供 APNs/云通知所需的
  系统互联网。iPhone 的 APNs 仍需要系统 Wi-Fi 或蜂窝数据。

参考：

- [Apple：iOS/iPadOS 支持的蓝牙 Profile](https://support.apple.com/en-ie/102842)
- [Apple Developer Forums：Core Bluetooth 不支持 PAN Profile 设备](https://developer.apple.com/forums/thread/726583)

这不是 U30 侧能通过蓝牙配置解决的；需要 AirSIM iPhone App 侧实现应用层通道，
或者使用 Apple 允许的其他网络能力。

## 建议 App 侧实现

优先实现 **BLE 应用层通知/来电通道**，而不是让 iPhone 获得通用互联网：

1. U30 侧确认 AirSIM agent 收到来电/云事件；U30 已有蜂窝网络。
2. 通过现有 BLE GATT 连接，把“来电/云通知/通话状态”作为控制事件发给 iPhone App。
   可以用已有 control characteristic，也可以新增通知 characteristic/协议，但需要
   App 和 U30 网关双方定义版本和兼容性。
3. iPhone App 在无互联网时收到 BLE 事件后，直接展示来电 UI 并调用 CallKit 进入
   来电界面。该路径不依赖 APNs。
4. App 需要保证 BLE 后台/锁屏/被系统挂起后的连接恢复和来电事件送达：
   - 使用 `bluetooth-central` 后台模式与状态恢复；
   - 适配 App 被终止后由 BLE 事件恢复的场景；
   - 处理 CallKit 与 BLE 事件的幂等，避免重复来电。
5. 接听后音频继续走 AirSIM 当前的 BLE 音频或 VoWLAN 音频路径；不要依赖 U30 HFP
   来承载 AirSIM PCM。U30 侧已有 HFP 通话保护，在 AirSIM 通话 active 时会暂停
   HFP，避免 iOS 把 AirSIM 音频路由到没有 PCM 桥接的 U30 HFP。
6. 工程师需要定义/验证无互联网情况下的信令来源：是 U30 的 AirSIM agent 直接提供
   来电事件，还是 AirSIM 云端事件由 U30 转发。若需要 U30 增加转发接口，请给出协议
   和字段。

如果要的是 iPhone 的“通用蓝牙上网”（让系统 APNs、浏览器等所有流量走 U30），
当前 iOS 公开能力下不可行；需要 Apple/MFi 级别能力，或者改走 Wi-Fi/热点。
本次需求应聚焦为 AirSIM 的 **BLE 通知/来电兜底**，而不是系统级 PAN。

## U30 侧现状

- U30 蓝牙 PAN NAP 已实现，供 Android 使用；Android 连接后可通过 U30 的 LAN
  DHCP/NAT 上网。
- U30 AirSIM agent 有蜂窝网络；蓝牙 VoBLE 网关支持控制/音频；HFP 主动连接已恢复。
- 目前 U30 没有给 iPhone 提供系统 PAN 客户端能力，且 iOS 也不允许第三方 App
  使用 PAN；因此本需求的核心必须由 iPhone App 侧补上 BLE 通知通道。

## 验收矩阵

| 场景 | 预期 |
|---|---|
| iPhone Wi-Fi 关闭、蜂窝关闭、BLE 已连接 | U30 来电能在 iPhone 展示并接听 |
| App 在前台 | 来电界面/控制正常，无互联网依赖 |
| App 在后台或锁屏 | BLE 事件能唤醒/恢复并展示来电 |
| App 被系统终止 | 已验证能恢复则记录；否则明确限制并给出系统要求 |
| 无 APNs、无 Wi-Fi | 不依赖系统互联网也能收到 AirSIM 来电事件 |
| 通话中 | 音频路径正确，不被 U30 HFP 抢占；HFP 保护不导致 AirSIM 无声 |
| 通话结束 | 返回 BLE 待机，可接下一通 |

## 可直接反馈给开发者的摘要

> 请支持 AirSIM iPhone App 在无 Wi-Fi/VoLWLAN、无蜂窝互联网时，通过已连接的
> U30 BLE 链路接收 AirSIM 来电/云通知并用 CallKit 接听。iOS 不能像 Android 那样
> 加入外部蓝牙 NAP，U30 标准蓝牙 PAN 无法给 iPhone 系统提供互联网/APNs；因此需要
> App 侧实现 BLE 应用层通知与来电通道（后台 BLE/状态恢复、通话状态幂等、音频走
> AirSIM 自身路径）。U30 有蜂窝网络，可配合提供事件/转发接口；协议需要双方约定。
