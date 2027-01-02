import SwiftUI
import UIKit

enum AppInformation {
    static let repositoryURL = URL(string: "https://github.com/kai-wu-cortex/AirSIM")!
    static let releasesURL = repositoryURL.appendingPathComponent("releases")
    static var version: String { version(info: Bundle.main.infoDictionary ?? [:]) }

    static func version(info: [String: Any]) -> String {
        let name = (info["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let build = (info["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let build else { return name ?? "未知版本" }
        return "\(name ?? "未知版本") (\(build))"
    }
}

/// 集中提供移动设备名称，避免 iPhone 上继续出现硬编码的 iPad 文案。
enum DeviceContext {
    static var displayName: String {
        UIDevice.current.userInterfaceIdiom == .phone ? "iPhone" : "iPad"
    }

    static var symbolName: String {
        UIDevice.current.userInterfaceIdiom == .phone ? "iphone" : "ipad"
    }
}

/// iPhone/iPad 端保留 Mac 版的外观选项。
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return L10n.t("跟随系统")
        case .light: return L10n.t("浅色")
        case .dark: return L10n.t("深色")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, zh, en
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return L10n.t("跟随系统")
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case forest, sky
    var id: String { rawValue }
    var title: String { self == .forest ? "墨绿" : "天蓝" }
    var accent: Color { self == .forest ? Color(red: 0.12, green: 0.47, blue: 0.38) : Color(red: 0.12, green: 0.56, blue: 0.88) }
}

/// Snapshot this preference when a call begins; never reconfigure live audio
/// because a settings view or another scene changes defaults mid-call.
enum CarrierRingbackPreference {
    static let key = "airsim.carrier-ringback-enabled"
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
    static func allowsReceiveOnly(enabled: Bool, outgoing: Bool, state: CallLifecycleState) -> Bool {
        enabled && outgoing && state == .connecting
    }
}

@MainActor
final class AppSettings: ObservableObject {
    @Published var theme: AppTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "airsim.ui-theme") }
    }
    @Published var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: L10n.appearanceKey) }
    }
    @Published var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: L10n.languageKey) }
    }
    @Published var hideUnknownSIMInRecents: Bool {
        didSet { UserDefaults.standard.set(hideUnknownSIMInRecents, forKey: "airsim.recents.hide-unknown-sim") }
    }

    init() {
        let defaults = UserDefaults.standard
        theme = AppTheme(rawValue: defaults.string(forKey: "airsim.ui-theme") ?? "sky") ?? .sky
        appearance = AppAppearance(rawValue: defaults.string(forKey: L10n.appearanceKey) ?? "") ?? .system
        language = AppLanguage(rawValue: defaults.string(forKey: L10n.languageKey) ?? "") ?? .system
        hideUnknownSIMInRecents = defaults.object(forKey: "airsim.recents.hide-unknown-sim") as? Bool ?? true
    }
}

/// 与 Mac 版一致的轻量本地化方案，避免首版引入重复字符串资源。
enum L10n {
    static let appearanceKey = "airsim.appearance"
    static let languageKey = "airsim.language"

    static var effectiveLanguage: AppLanguage {
        let saved = AppLanguage(rawValue: UserDefaults.standard.string(forKey: languageKey) ?? "") ?? .system
        if saved != .system { return saved }
        return (Locale.preferredLanguages.first ?? "").lowercased().hasPrefix("zh") ? .zh : .en
    }

    static func t(_ key: String) -> String {
        guard effectiveLanguage == .en else { return key }
        return english[key] ?? key
    }

    private static let english: [String: String] = [
        "全部": "All", "未接来电": "Missed", "搜索号码": "Search numbers",
        "重拨": "Redial", "运营商语音资源不足，通话中断": "Call dropped due to limited carrier capacity",
        "运营商语音资源不足": "Carrier voice capacity unavailable",
        "无法确认原 SIM，请在拨号页选卡。": "Original SIM unavailable. Choose a SIM in Dial.",
        "原设备的 VoWLAN 连接不可用，未重拨。": "The original phone is unavailable over VoWLAN. No call was placed.",
        "查看设备信息": "View device details", "长按查看设备信息": "Touch and hold for device details",
        "设备已移除": "Device removed", "当前": "Current", "上次在线": "Last seen online", "关闭卡片": "Close card",
        "关闭": "Off", "云端": "Cloud", "通话卡": "Calls", "暂无 SIM 卡信息": "No SIM details available",
        "请在拨号页选择通话卡": "Choose a SIM for calls in Dial.", "号码未提供": "Number unavailable",
        "信号 %d 格": "%d bars of signal", "正在充电": "Charging", "未充电": "Not charging",
        "电量待刷新": "Battery level unavailable", "安卓电量 %d%%，%@": "Android battery %d%%, %@",
        "隐藏未知 SIM 提示": "Hide Unknown SIM Notices",
        "列表省略缺失信息和当前可用卡片，通话详情仍显示完整信息。": "Hide missing details and alternative SIMs in Recents. Call details still show all available information.",
        "%d 次通话": "%d calls", "信息 · 短信": "Text Message",
        "拨号": "Dial", "最近": "Recents", "最近通话": "Recents", "短信": "Messages", "联系人": "Contacts", "通讯录": "Contacts", "设置": "Settings",
        "赞助 AirSIM": "Support AirSIM", "当前版本更新内容": "What’s New",
        "首页": "Home", "设备": "Devices", "通信": "Phone", "支持": "Support",
        "通信设置": "Calls & Messages", "帮助与支持": "Help & Support",
        "连接与设备": "Connections & Devices", "添加设备": "Add Device", "连接你的安卓手机或 U30 Air": "Connect an Android phone or U30 Air",
        "通话连接方式": "Call Connection", "云端 Relay": "Cloud Relay", "当前连接详情": "Connection Details",
        "收起键盘": "Dismiss Keyboard", "使用自建 Relay": "Use Self-Hosted Relay",
        "普通 Relay": "Standard Relay", "服务器配置": "Server Setup",
        "扫描自建 Relay 二维码": "Scan Relay QR Code", "粘贴配置链接": "Paste Setup Link",
        "普通 Relay 自带推送。仅在使用自己的服务器时打开此开关。": "Standard Relay includes push notifications. Turn this on to use your own server.",
        "已选择普通 Relay，云端通知已关闭。仅在使用自己的服务器时打开此开关。": "Standard Relay is selected. Cloud notifications are off. Turn this on to use your own server.",
        "等待扫码或粘贴配置。确认前保留普通 Relay 的设置。": "Scan a QR code or paste a setup link. Standard Relay stays selected until you confirm.",
        "云端通话和短信使用自建服务器。需要锁屏提醒时，可单独开启唤醒。": "Calls and messages use your server. Enable wake separately for lock screen alerts.",
        "了解纯本地模式": "About Local-Only Mode", "来电与短信": "Calls & Messages", "通知转发": "Notification Forwarding",
        "后台运行": "Background Activity", "系统权限": "System Permissions", "外观与偏好": "Appearance & Preferences",
        "语言与辅助功能": "Language & Accessibility", "灵动岛与小组件": "Dynamic Island & Widgets", "设备显示顺序": "Device Order",
        "帮助与诊断": "Help & Diagnostics", "检查连接": "Check Connection", "详细日志与技术信息": "Logs & Technical Details",
        "提交反馈": "Send Feedback", "安卓下载与更新": "Android Downloads & Updates", "关于 AirSIM": "About AirSIM",
        "Standalone · GitHub 正式版本": "Standalone · GitHub releases", "%d 台已配对 · %@": "%d paired · %@",
        "输入号码": "Enter number", "接听": "Accept", "拒接": "Decline", "挂断": "End", "静音": "Mute",
        "取消静音": "Unmute", "扬声器": "Speaker", "录音": "Record", "停止录音": "Stop Recording", "通话中": "On Call",
        "通话录音": "Call Recordings", "录音中": "Recording", "录音已保存": "Recording saved",
        "此 iPhone 尚未接入双向通话音频，暂时无法录音。": "Recording requires two-way call audio on this iPhone.",
        "未收到通话音频，没有保存录音。": "No call audio was received. No recording was saved.",
        "录音保存失败，请检查 iPhone 可用空间。": "Recording could not be saved. Check iPhone storage.",
        "无法开始录音，请检查 iPhone 可用空间。": "Could not start recording. Check iPhone storage.",
        "录制双方通话并保存到此 iPhone": "Record both sides of the call and save on this iPhone",
        "停止并保存到最近通话中的通话录音": "Stop and save to Call Recordings in Recents",
        "等待接听": "Waiting", "正在重连": "Reconnecting", "暂无通话记录": "No Recents", "新信息": "New Message", "收件人": "To",
        "短信内容": "Message", "发送": "Send", "已发送": "Sent", "取消": "Cancel", "刷新": "Refresh", "暂无短信": "No Messages",
        "读取后自动清理模块短信": "Auto-clean module SMS after reading", "清空全部短信": "Clear all SMS",
        "搜索姓名或号码": "Search name or number", "授权访问通讯录": "Allow Contacts Access", "通讯录为空": "No contacts",
        "搜索姓名、号码或短信内容": "Search name, number or message", "未找到匹配的短信": "No matching messages",
        "状态": "Status", "通用": "General", "网络": "Network", "定位": "Location", "eSIM / 卡片": "eSIM / Card",
        "AT 调试": "AT Debug", "网络诊断": "Network Diagnostics", "运营商": "Operator", "SIM 卡": "SIM Card",
        "网络模式": "Network Mode", "信号强度": "Signal", "下载速度": "Download", "上传速度": "Upload",
        "本次流量": "Session Data", "允许 4G 上网": "Allow 4G Data", "检查 4G 出口": "Check 4G Route",
        "检查代理出口": "Check Proxy Route", "重启模块": "Reboot Module", "GPS 定位": "GPS Positioning",
        "等待定位": "Waiting for fix", "坐标": "Coordinates", "卫星": "Satellites", "卡片类型": "Card Type",
        "下载新 Profile": "Download New Profile", "通讯录检测": "Phonebook Check", "AT 指令": "AT Command",
        "发送 AT": "Send AT", "外观": "Appearance", "显示模式": "Display Mode", "语言": "Language", "跟随系统": "Follow System",
        "浅色": "Light", "深色": "Dark", "模块代理": "Module Agent", "在线": "Online", "离线": "Offline",
        "未查看": "Unseen", "标为已读": "Mark as Read", "全部标为已读": "Mark All as Read",
        "全部已读": "Read All", "已读": "Read", "刷新短信": "Refresh Messages",
        "将全部未接来电标为已读": "Mark All Missed Calls as Read", "选择通话记录": "Select Calls",
        "没有未读的未接来电": "No unread missed calls",
        "已将 %d 通未接来电标为已读": "Missed calls marked as read: %d",
        "未能保存已读状态，请重试": "Couldn’t save read status. Try again.",
        "暂无未接来电": "No missed calls", "未找到匹配号码": "No matching numbers",
        "通话记录筛选": "Filter calls",
        "全选": "Select All", "取消全选": "Deselect All", "部分已选": "Partially Selected",
        "删除全部记录": "Delete All Calls", "删除 %d 条记录": "Delete %d Calls",
        "删除该号码的全部本机通话记录？": "Delete all local calls for this number?",
        "删除所选本机通话记录？": "Delete the selected local calls?",
        "仅删除此 iPhone 的通话记录，已保存的录音和安卓系统记录会保留。": "This removes calls from this iPhone only. Saved recordings and Android call history are kept.",
        "%d 条未读短信": "%d unread messages",
        "未接": "Missed", "呼入": "Incoming", "呼出": "Outgoing", "处理中": "Working", "保存": "Save",
        "删除": "Delete", "切换": "Switch", "重命名": "Rename", "错误": "Error",
        "清空": "Clear", "清空号码": "Clear number",
        "复制": "Copy", "选择文本": "Select", "更多…": "More…",
        "选择短信": "Select Message", "取消选择": "Cancel Selection",
        "删除所选短信": "Delete Selected Messages", "共享所选短信": "Share Selected Messages",
        "已选 %d 条": "%d Selected", "删除所选 %d 条短信？": "Delete %d Messages?",
        "复制最新短信": "Copy Latest Message", "复制整段会话": "Copy Conversation",
        "复制短信": "Copy Messages",
        "短信操作": "Message Actions", "选择会话": "Select Conversations",
        "完成选择": "Done", "删除所选会话": "Delete Selected Conversations",
        "1 条短信": "1 Message", "%d 条短信": "%d Messages",
        "仅删除此 iPhone 上 AirSIM 内的记录，不删除安卓系统短信。": "Only deletes records in AirSIM on this iPhone, not SMS on Android."
    ]
}
