import SwiftUI
import CoreImage.CIFilterBuiltins
import WebKit

enum AppUpdatePresentation: Identifiable {
    case notes
    case result(AppUpdateResult)
    case android(AndroidStandaloneRelease)
    var id: String {
        switch self { case .notes: return "notes"; case .result: return "result"; case .android: return "android" }
    }
}

enum AppReleaseNotes {
    // Bundled: showing installed-version notes never needs GitHub, Relay or pairing.
    // Keep this summary in sync with the candidate's source and docs when publishing.
    static let items = [
        "通话接通后可手动录音。在「最近通话」点波形图标即可播放、导出、分享或批量删除录音。",
        "云端通话接通后会检查双向音频。对方听不见时，AirSIM 会尝试恢复上行音频，保留当前通话。",
        "离线期间积压的旧短信可静默补收。建议同时更新安卓端和自建 Relay。",
        "最近通话默认隐藏未知 SIM 提示，可在「设置」的「来电与短信」中恢复显示。",
        "收到有效配对回执后，iPhone 会立即保存设备。设备暂时离线时，仍可在已配对设备中找到。",
        "重新配对时更新原设备的连接凭据，减少旧连接干扰云端短信解密的情况。",
        "合并同一条短信的多路提醒。能确认运营商原始号码时，回复使用短信号码，避免误用通知标题。",
        "新增帮助与支持、隐私政策和许可说明入口；按实际用途补齐各组件隐私清单。",
        "灵动岛切换设备后同步当前标记与所在页，紧凑态跟随当前设备；支持多设备动态布局、运营商标签和号码尾号隐私模式。",
        "通话中可收起通话页查看与回复短信，再返回同一通电话；补齐系统接听和系统发起通话的 AirSIM 本地记录。",
        "最近通话回拨优先使用原记录的设备和 SIM。无法确认时，使用拨号页当前选择的设备和 SIM。",
        "完善局域网与 Tailscale 已保存地址的自动恢复，以及蓝牙断线返回后的认证重连；需同步更新安卓端。",
        "勿扰或专注模式正常过滤来电时，不再显示通用启动失败提示；iPhone 接听后通知 Watch 停止响铃。",
        "修正未知卡槽显示成 SIM 0 或问号的问题，保留号码与信号；尚未取得真实卡槽时显示 SIM 未知。",
        "新增默认关闭的远程通话音频隔离实验选项，并完善云端接听进度和失败原因反馈。",
        "短信列表增加日期与时间；点通知进入会话后同步已读状态，返回列表和小组件不再保留该条未读标记。",
        "短信会话采用连续的页面过渡、随手势返回和上下渐进模糊；优化输入栏与底部标签切换，减少跳动。",
        "发送结果待确认时使用中文说明并保留编辑内容，不自动重复发送；发送成功后显示发信记录。",
        "灵动岛可分别开关手机号与信号；紧凑双卡使用上方信号柱和下方圆点，不显示卡号数字。",
        "完善锁屏云端接听、返回 App 的通话接管及音频启动；恢复连接与设备中的 Relay 地址配置入口。",
        "云端模块信号按设备和实际采样时间展示，需要配套更新 Relay 与模块 Agent；过期或未知信号不冒充零格。",
        "新增已保存端点管理，可单独删除失效地址；同一设备、同一主机和传输类型的新端口验证成功后替换旧端口。",
        "号码不再因信号未知或过期而消失，按 SIM 显示已有号码和各卡信号；修复双卡信号采样混用。",
        "移除配对设备和小组件设备目录的数量限制；灵动岛仍按页展示。",
        "清理兼容 IMS 来电中的 SIP／TEL 号码格式，改善来电显示与联系人匹配。",
        "完善同网段局域网连接候选选择与恢复，保留通话中的路线保护。",
        "恢复熟悉的拨号、最近通话、短信头像与通话界面；保留通话、短信和连接修复。",
        "修复 iPhone 与 Watch 已确认的 PushKit 来电上报崩溃路径；仍需真实锁屏来电回归。",
        "完善 Root 短信逐段系统回执与安全回退；修复云端 SIM 标识兼容和呼出接通状态处理。",
        "灵动岛与桌面小组件展示各张 SIM 的有效信号；需要兼容安卓上报，无可靠采样时隐藏信号。",
        "蓝牙来电会等待已配对设备恢复认证，再沿蓝牙链路接听；固定蓝牙模式不改用云端接听。",
        "优化蓝牙运营商接通前语音的合包与传输节奏；保留只接收音频、不提前计时和不开启麦克风。",
        "修复部分安卓短信 SIM 映射与发送回执，发送结果不确定时不重复发送；确认成功后保留 iPhone 发信记录。",
        "蓝牙模式补齐安卓电量展示，云端模式补齐 SIM 选择；Watch 来电与短信按设备身份同步。",
        "云端音频缓冲新增自动、稳定优先与手动模式，支持 720 ms 弱网测试；从下一通电话生效，更大缓冲也会增加对话延迟。",
        "运营商接通前语音可在设置中开关；兼容端支持云端短信端到端加密，通知显示对应 SIM，并改进未接提醒去重。",
        "VoWLAN、蓝牙与云端支持兼容设备的运营商早期媒体；接通前只接收语音，不提前计时或开启麦克风。",
        "修复 U30Air 云端旧协议的公告播放，以及听筒和扬声器切换后的声音中断。",
        "灵动岛用 Wi-Fi、蓝牙、双通道组合和云朵区分连接状态；活动过期不会直接标记设备离线。",
        "设置按连接、来电短信、灵动岛小组件等分类，减少重复入口；底部标签保持展开。",
        "短信支持搜索联系人、号码和消息内容；大尺寸小组件最多展示 5 条最近通话和短信。",
        "支持连接运行兼容 AirSIM 设备端的 U30Air，在 iPhone 上使用通话与短信功能。",
        "桌面与锁屏小组件展示设备状态；支持的桌面尺寸提供设备与连接模式切换、最近通话和短信内容摘要。",
        "小组件支持后台切换，显示设备上报的电量；刷新由系统调度，无有效采样时显示未知。",
        "试验性 TLS 公网域名配对与直连：通过自建 HTTPS／TLS 入口完成首次配对，或为已配对设备添加公网入口。",
        "最近通话与短信的底部标签、小组件标题显示未接／未读数量，对应记录也有醒目标记。",
        "呼出结束时按通话身份停止等待音与计时；网络波动不会自动重复拨号。"
    ]
    static let limitations = "Redmi、MU300 等设备若未提供真实卡槽，仍可能显示 SIM 未知；本次显示修正不等于设备端映射已修复。音频隔离为默认关闭的实验选项。云端缓冲只调整接收播放，旧 Agent 仅 iPhone 侧生效；U30Air 缓冲适配不包含在本次 App 更新中。短信加密需兼容两端与 Relay 协商，已有配对请检查加密状态。U30Air 需运行兼容设备端。运营商早期媒体依赖兼容 Agent、手机音频能力和运营商实际下行，不保证每次拒接或挂断都有公告。TLS 公网功能为试验性，需要可入站的自建网关、有效证书及独立音频转发；不自动穿透 NAT，也不新增后台推送。小组件刷新由系统调度，模式切换不代表已连接。GitHub 发布不代表 TestFlight 已可更新。"
}

enum AppUpdateChannel {
    // Explicit distribution configuration, permanent for the shipped binary.
    // Not based on reviewer identity, remote flags or the time of review.
    static var isAppStoreDistribution: Bool {
        isAppStoreDistribution(channel: Bundle.main.object(forInfoDictionaryKey: "AirSIMDistributionChannel") as? String)
    }
    static func isAppStoreDistribution(channel: String?) -> Bool { channel == "appstore" }
    static var isTestFlight: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
            && Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") == nil
    }
    static var title: String {
        if isTestFlight { return "TestFlight" }
        return isAppStoreDistribution ? "App Store" : "自签／侧载或其他安装渠道"
    }
}

struct AppUpdateSheet: View {
    let presentation: AppUpdatePresentation
    @ObservedObject var updates: AppUpdateController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            switch presentation {
        case .notes:
            NewFeatureOnboardingView(
                version: AppInformation.version,
                onConfirm: {
                    updates.acknowledgeNotes()
                    dismiss()
                }, androidUpdates: updates
            )
        case .android(let release):
            NavigationStack {
                AndroidStandaloneDownloadView(updates: updates, announcement: release)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("知道了") {
                                updates.acknowledgeAndroidRelease(release)
                                dismiss()
                            }
                        }
                    }
            }
        case .result(let result):
            NavigationStack {
                List {
                    Section { Text(result.message) }
                    if let candidate = result.candidate {
                        Section("公开版本 \(candidate.version)（\(candidate.build)）") {
                            Text(candidate.notes.isEmpty ? "请查看发布页中的更新说明。" : candidate.notes)
                                .textSelection(.enabled)
                            Link("查看 GitHub 发布说明", destination: candidate.page)
                        }
                        Section("如何更新") {
                            Text(AppUpdateChannel.isTestFlight
                                ? "请打开 TestFlight 查看此 App 是否已有可用构建。GitHub 发布不代表 Apple 已处理完成或测试者可更新。"
                                : "GitHub IPA 需要侧载工具重新签名后安装，不能直接安装。使用 TestFlight 的用户请在 TestFlight 中检查。")
                            Text("不会自动下载安装，也不会更改配对、通话或 AVF Agent。")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("应用更新")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("知道了") {
                            if let candidate = result.candidate { updates.acknowledgeUpdate(candidate) }
                            dismiss()
                        }
                    }
                }
            }
        }
        }
        .interactiveDismissDisabled()
    }
}

private struct NewFeaturePage: Identifiable {
    let id: Int
    let kicker: String
    let title: String
    let body: String
    let symbol: String
    let accent: Color
    let demo: NewFeatureDemo
}

private enum NewFeatureCatalog {
    static let pages: [NewFeaturePage] = [
        NewFeaturePage(
            id: 31, kicker: "通话录音",
            title: "手动录音，\n保存在 iPhone 上",
            body: "告知对方后，接通时点右上角的录音按钮。录音保存在本机，点「最近通话」里的波形图标即可回放、分享或批量删除。",
            symbol: "waveform", accent: .pink, demo: .recordings
        ),
        NewFeaturePage(
            id: 32, kicker: "云端通话",
            title: "接通后，\n自动检查双向声音",
            body: "如果对方突然听不到你的声音，AirSIM 会尝试恢复音频传输，无需重新拨号。请同时更新安卓端。",
            symbol: "phone.connection.fill", accent: .cyan, demo: .cloudAudio
        ),
        NewFeaturePage(
            id: 33, kicker: "短信通知",
            title: "旧短信补收，\n少一些打扰",
            body: "设备恢复联网时，超过 15 分钟的积压短信会尝试静默补收。新短信照常提醒。自建 Relay 的用户请同步更新服务端。",
            symbol: "message.fill", accent: .green, demo: .smsReading
        ),
        NewFeaturePage(
            id: 19, kicker: "设备切换与 SIM 展示",
            title: "选中哪台手机，\n灵动岛就跟随哪台",
            body: "同步当前设备与所在页，紧凑态跟随所选手机。支持运营商标签与号码尾号隐私模式；未知卡槽不再显示 SIM 0 或问号，也不会被猜成 SIM 1。",
            symbol: "simcard", accent: .cyan, demo: .simPrivacy
        ),
        NewFeaturePage(
            id: 20, kicker: "通话与短信",
            title: "通话不挂断，\n短信也能处理",
            body: "收起通话页即可查看和回复短信，再返回同一通电话。补齐系统通话的本地记录；从最近通话回拨时优先沿用原设备和 SIM。",
            symbol: "message", accent: .green, demo: .smsReading
        ),
        NewFeaturePage(
            id: 21, kicker: "连接恢复与来电",
            title: "离开局域网，\n继续寻找可用路线",
            body: "恢复时核对已保存的局域网和 Tailscale 地址，改善蓝牙返回后的重连。勿扰过滤不再误报通用错误；iPhone 接听后通知 Watch 停止响铃。",
            symbol: "network", accent: .blue, demo: .connectionModes
        ),
        NewFeaturePage(
            id: 16, kicker: "短信阅读与交互",
            title: "何时收到，\n是否已读，一眼清楚",
            body: "列表同时显示日期和时间。点通知进入会话后同步已读；滑动返回与输入栏过渡更连贯，顶部和底部以渐进模糊衔接。",
            symbol: "message", accent: .green, demo: .smsReading
        ),
        NewFeaturePage(
            id: 17, kicker: "灵动岛双卡与隐私",
            title: "两张卡的信号，\n更紧凑地看",
            body: "紧凑态上方为 SIM 1 信号柱，下方为 SIM 2 圆点，不显示数字角标。手机号与信号可分别开关；未知信号不冒充零格；最近有效读数过期后变淡，号码按独立开关显示。",
            symbol: "cellularbars", accent: .cyan, demo: .simPrivacy
        ),
        NewFeaturePage(
            id: 18, kicker: "云端接听与设置",
            title: "锁屏接听，\n返回仍是同一通电话",
            body: "优化系统接听后的通话状态与音频接管。Relay 地址入口恢复到连接与设备；模块云端信号还需配套更新 Relay 和 Agent。",
            symbol: "phone.connection", accent: .blue, demo: .connectionModes
        ),
        NewFeaturePage(
            id: 14, kicker: "端点管理",
            title: "清理旧地址，\n保留设备配对",
            body: "在地址与配对信息中删除失效端点。相同主机的新端口验证成功后替换旧端口，不清除短信、通话记录或配对密钥。通话中暂不可删除。",
            symbol: "network", accent: .cyan, demo: .endpointManagement
        ),
        NewFeaturePage(
            id: 15, kicker: "号码与设备",
            title: "信号未知，\n号码依然保留",
            body: "各张 SIM 显示已有号码与对应信号，信号过期不再隐藏号码。移除设备目录数量限制，灵动岛按页查看。安卓需配套更新；SIM 未提供号码时无法凭空获取。",
            symbol: "simcard", accent: .green, demo: .simSignals
        ),
        NewFeaturePage(
            id: 12, kicker: "多卡信号与稳定性",
            title: "分卡查看信号，\n确认短信发送结果",
            body: "灵动岛和小组件显示各张 SIM 的有效信号，未知采样不冒充零格，过期读数以淡色提示。完善系统短信回执，并修复已确认的 iPhone 与 Watch 来电上报崩溃路径。需配套更新。",
            symbol: "antenna.radiowaves.left.and.right", accent: .green, demo: .simSignals
        ),
        NewFeaturePage(
            id: 9, kicker: "蓝牙连接与音频",
            title: "来电沿蓝牙接听，\n提示语音更连贯",
            body: "来电唤醒后等待已配对设备恢复认证，固定蓝牙模式不改走云端。优化接通前语音传输，只接收真实下行，不提前计时或开启麦克风。需两端配套更新。",
            symbol: "waveform", accent: .cyan, demo: .bluetoothRecovery
        ),
        NewFeaturePage(
            id: 10, kicker: "短信发送与记录",
            title: "确认发送结果，\n留住每条发信",
            body: "修复部分安卓的 SIM 映射与 Shizuku 发送回执。系统确认发送成功后，iPhone 保存发信内容；结果不确定时停止重试，避免重复发送。收达仍以对方为准。",
            symbol: "message", accent: .green, demo: .smsReceipt
        ),
        NewFeaturePage(
            id: 6,
            kicker: "云端音频缓冲",
            title: "网络有起伏，\n声音多一份余量",
            body: "自动保持原有策略；稳定优先增加缓冲，手动可选 720 ms。更大缓冲可缓解短暂卡顿，也会增加对话延迟。从下一通云端电话生效。",
            symbol: "waveform",
            accent: .cyan,
            demo: .audioBuffer
        ),
        NewFeaturePage(
            id: 7,
            kicker: "运营商接通前语音",
            title: "先听到真实提示，\n接通后再计时",
            body: "在设置中选择是否接收运营商彩铃与提示。兼容的 VoWLAN、蓝牙和云端链路均可使用；接通前只接收下行，不开启麦克风。不保证每次都有公告。",
            symbol: "phone.waveform",
            accent: .green,
            demo: .carrierAudio
        ),
        NewFeaturePage(
            id: 0,
            kicker: "U30Air 支持",
            title: "连接 U30Air，\n电话短信随身用",
            body: "连接运行兼容 AirSIM 设备端的 U30Air，在 iPhone 上拨打、接听电话和收发短信。请先更新设备端并完成配对。",
            symbol: "phone.connection.fill",
            accent: .cyan,
            demo: .u30Air
        ),
        NewFeaturePage(
            id: 1,
            kicker: "桌面与锁屏小组件",
            title: "不用打开 App，\n常用信息一眼可见",
            body: "查看设备状态和电量，大尺寸最多展示 5 条最近通话与短信内容；支持的桌面尺寸可切换设备和连接模式。刷新由系统调度。",
            symbol: "rectangle.grid.2x2.fill",
            accent: .green,
            demo: .widgetSummary
        ),
        NewFeaturePage(
            id: 2,
            kicker: "TLS 公网 · 试验性",
            title: "用自己的域名，\n在外也能配对直连",
            body: "通过自建 HTTPS／TLS 网关完成首次配对，或为已有设备添加公网入口。需可入站网络、有效证书和独立音频转发；配置页内附使用教程。",
            symbol: "lock.shield.fill",
            accent: .blue,
            demo: .publicTLS
        ),
        NewFeaturePage(
            id: 3,
            kicker: "短信加密 · SIM 与未接提醒",
            title: "消息更安心，\n来电更清楚",
            body: "兼容两端协商后，云端短信支持端到端加密。来电与短信显示对应 SIM；改进未接通知与过期提醒清理，保留未读、未接数字标记。",
            symbol: "app.badge.fill",
            accent: .orange,
            demo: .secureNotifications
        ),
    ]
}

struct NewFeatureOnboardingView: View {
    let version: String
    let onConfirm: () -> Void
    var androidUpdates: AppUpdateController? = nil
    @State private var showingAndroidDownload = false
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selected: NewFeaturePage { NewFeatureCatalog.pages[page] }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.black,
                    selected.accent.opacity(0.34),
                    Color.black,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: page)

            TabView(selection: $page) {
                ForEach(Array(NewFeatureCatalog.pages.enumerated()), id: \.element.id) { index, item in
                    NewFeaturePageView(item: item, isActive: page == index)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: page)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("AirSIM")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("版本 \(version)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Button("确定") { onConfirm() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(.white, in: Capsule())
                    .accessibilityLabel("确定并关闭新功能介绍")
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 7) {
                    ForEach(NewFeatureCatalog.pages.indices, id: \.self) { index in
                        Capsule()
                            .fill(index == page ? .white : .white.opacity(0.25))
                            .frame(width: index == page ? 22 : 7, height: 7)
                            .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.8), value: page)
                    }
                }
                if androidUpdates != nil {
                    Button { showingAndroidDownload = true } label: {
                        Label("下载安卓端 · Standalone", systemImage: "arrow.down.circle")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    }.accessibilityIdentifier("onboarding.androidDownload")
                } else {
                    Link("下载安卓端 · Standalone", destination: AndroidStandaloneReleasePolicy.latestPage)
                }
                Text("左右滑动 · 查看全部新功能")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.bottom, 6)
            }
            .padding(.top, 4)
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showingAndroidDownload) {
            if let androidUpdates {
                NavigationStack {
                    AndroidStandaloneDownloadView(updates: androidUpdates)
                        .toolbar { ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { showingAndroidDownload = false }
                        } }
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct NewFeaturePageView: View {
    let item: NewFeaturePage
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            FeatureDemoView(demo: item.demo, isActive: isActive)
                .accessibilityHidden(true)
                .frame(height: 220)
                .padding(.horizontal, 4)
                .opacity(isActive ? 1 : 0.55)
                .scaleEffect(isActive ? 1 : 0.94)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isActive)
                .padding(.bottom, 22)

            Text(item.kicker.uppercased())
                .font(.caption.weight(.bold))
                .tracking(2.2)
                .foregroundStyle(item.accent)

            Text(item.title)
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .minimumScaleFactor(0.8)
                .padding(.top, 8)

            Text(item.body)
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.68))
                .lineSpacing(4)
                .padding(.top, 14)
                .padding(.horizontal, 8)

            Spacer(minLength: 18)
        }
        .padding(.horizontal, 28)
        .opacity(isActive ? 1 : 0.55)
        .scaleEffect(isActive ? 1 : 0.94)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isActive)
        .accessibilityElement(children: .combine)
    }
}


private enum NewFeatureDemo: String {
    case recordings, cloudAudio
    case u30Air, widgetSummary, publicTLS, unreadBadges, connectionModes, settingsOverview, audioBuffer, carrierAudio, secureNotifications, bluetoothRecovery, smsReceipt, simSignals, endpointManagement, smsReading, simPrivacy
}

private struct FeatureDemoView: View {
    let demo: NewFeatureDemo
    let isActive: Bool

    var body: some View {
        switch demo {
        case .recordings:
            VStack(spacing: 20) {
                HStack {
                    Label("通话录音", systemImage: "waveform").font(.headline)
                    Spacer()
                    Image(systemName: "square.and.arrow.up")
                }
                HStack(spacing: 4) {
                    ForEach(0..<31, id: \.self) { index in
                        Capsule()
                            .fill(index < 14 ? Color.pink : Color.white.opacity(0.32))
                            .frame(maxWidth: 4)
                            .frame(height: CGFloat([10, 28, 52, 32, 16, 42, 22, 34, 12][index % 9]))
                    }
                }
                HStack {
                    Image(systemName: "play.fill")
                    Text("00:18").monospacedDigit()
                    Spacer()
                    Text("00:40").monospacedDigit().foregroundStyle(.secondary)
                }.font(.subheadline)
            }
            .foregroundStyle(.white)
            .padding(22).frame(maxWidth: 306)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
        case .cloudAudio:
            HStack(spacing: 18) {
                Image(systemName: "iphone")
                VStack(spacing: 12) {
                    Image(systemName: "arrow.right").foregroundStyle(.green)
                    Image(systemName: "cloud.fill").foregroundStyle(.cyan)
                    Image(systemName: "arrow.left").foregroundStyle(.green)
                }
                Image(systemName: "rectangle.portrait")
            }
            .font(.system(size: 40, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 40).padding(.vertical, 22)
            .background(.black, in: RoundedRectangle(cornerRadius: 30))
        case .connectionModes:
            VStack(spacing: 24) {
                HStack(spacing: 22) {
                    ForEach([LiveActivityConnectionMark.vowlan, .bluetooth, .dualLocal, .cloud], id: \.self) { mark in
                        VStack(spacing: 12) {
                            LiveActivityConnectionIcon(mark: mark, size: 25)
                            Text(mark == .dualLocal ? "双通道" : mark.title)
                                .font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                        }
                    }
                }
                .padding(24).background(.black, in: Capsule())
                Text("连接状态示意").font(.caption).foregroundStyle(.secondary)
            }
        case .settingsOverview:
            VStack(alignment: .leading, spacing: 16) {
                Label("搜索联系人、号码或短信内容", systemImage: "magnifyingglass")
                    .font(.subheadline).foregroundStyle(.secondary)
                Divider().overlay(.white.opacity(0.15))
                Label("连接与设备", systemImage: "antenna.radiowaves.left.and.right")
                Label("来电与短信", systemImage: "phone")
                Label("灵动岛与小组件", systemImage: "rectangle.on.rectangle")
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(.white)
            .padding(24).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
        default:
            WebFeatureDemoView(demo: demo, isActive: isActive)
        }
    }
}

private struct WebFeatureDemoView: UIViewRepresentable {
    let demo: NewFeatureDemo
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var animationEnabled: Bool { isActive && !reduceMotion && scenePhase == .active }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        load(view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        load(view, coordinator: context.coordinator)
    }

    private func load(_ view: WKWebView, coordinator: Coordinator) {
        let key = "\(demo.rawValue)-\(animationEnabled)"
        guard coordinator.key != key else { return }
        coordinator.key = key
        view.loadHTMLString(FeatureDemoHTML.html(for: demo, animated: animationEnabled), baseURL: nil)
    }

    final class Coordinator { var key: String? }
}

private enum FeatureDemoHTML {
    // Bundled, decorative illustrations. Never fetch resources or use real device data.
    static func html(for demo: NewFeatureDemo, animated: Bool) -> String {
        let illustration: String
        switch demo {
        case .smsReading: illustration = smsReading
        case .simPrivacy: illustration = simPrivacy
        case .endpointManagement: illustration = endpointManagement
        case .simSignals: illustration = simSignals
        case .bluetoothRecovery: illustration = bluetoothRecovery
        case .smsReceipt: illustration = smsReceipt
        case .audioBuffer: illustration = audioBuffer
        case .carrierAudio: illustration = carrierAudio
        case .secureNotifications: illustration = secureNotifications
        case .u30Air: illustration = u30Air
        case .widgetSummary: illustration = widgetSummary
        case .publicTLS: illustration = publicTLS
        case .unreadBadges: illustration = unreadBadges
        case .recordings, .cloudAudio, .connectionModes, .settingsOverview: illustration = "" // Rendered natively above.
        }
        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>
        html,body{margin:0;width:100%;height:100%;background:transparent;overflow:hidden}
        svg{display:block;width:100%;height:100%}
        text{font-family:-apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif}
        .buffer-fill{transform-origin:42px 0;animation:buffer-fill 4s ease-in-out infinite}
        @keyframes buffer-fill{0%,100%{transform:scaleX(.3)}45%,75%{transform:scaleX(1)}}
        .route{stroke-dasharray:6 7;animation:flow 2s linear infinite}
        .pulse{transform-box:fill-box;transform-origin:center;animation:pulse 3s ease-in-out infinite}
        .reveal{animation:reveal 4s ease-in-out infinite}
        .delayed{animation-delay:.5s}
        .mode-a{animation:mode-a 6s ease-in-out infinite}
        .mode-b{opacity:0;animation:mode-b 6s ease-in-out infinite}
        @keyframes flow{to{stroke-dashoffset:-26}}
        @keyframes pulse{0%,70%,100%{transform:scale(1)}82%{transform:scale(1.12)}90%{transform:scale(1)}}
        @keyframes reveal{0%,100%{opacity:.5}25%,80%{opacity:1}}
        @keyframes mode-a{0%,40%,100%{opacity:1}50%,90%{opacity:0}}
        @keyframes mode-b{0%,40%,100%{opacity:0}50%,90%{opacity:1}}
        body.still *{animation:none!important}
        @media(prefers-reduced-motion:reduce){*{animation:none!important}}
        </style></head><body class="\(animated ? "animated" : "still")">
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 360 220" aria-hidden="true">
        \(illustration)
        </svg></body></html>
        """
    }

    private static let smsReading = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#152D29"/>
    <text x="40" y="52" fill="#BDE6CD" font-size="14">短信 · 阅读状态示意</text>
    <rect x="38" y="67" width="284" height="71" rx="18" fill="#254537"/>
    <circle cx="64" cy="98" r="16" fill="#6A97AD"/>
    <text x="91" y="93" fill="white" font-size="16">示例联系人</text>
    <text x="91" y="117" fill="#BDE6CD" font-size="12">点通知进入会话</text>
    <text x="300" y="92" text-anchor="end" fill="#D7E9DF" font-size="13">11月27日</text>
    <text x="300" y="114" text-anchor="end" fill="#A4C1AF" font-size="12">10:21</text>
    <g class="mode-a"><circle cx="95" cy="165" r="4" fill="#42D985"/><text x="110" y="170" fill="white" font-size="14">未读 → 打开会话</text></g>
    <g class="mode-b"><path d="M88 163l6 6 12-14" stroke="#42D985" stroke-width="3" fill="none"/><text x="115" y="170" fill="#BDE6CD" font-size="14">已读 · 返回列表已同步</text></g>
    """

    private static let simPrivacy = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#142535"/>
    <rect x="84" y="42" width="192" height="66" rx="33" fill="#02080C" stroke="#345970"/>
    <path d="M105 65q15-13 30 0m-25 5q10-8 20 0m-15 5q5-3 10 0" stroke="#42D985" stroke-width="3" fill="none" stroke-linecap="round"/>
    <g fill="#42D985"><rect x="223" y="68" width="5" height="7" rx="2"/><rect x="231" y="63" width="5" height="12" rx="2"/><rect x="239" y="58" width="5" height="17" rx="2"/><rect x="247" y="53" width="5" height="22" rx="2"/><circle cx="225.5" cy="84" r="2.5"/><circle cx="233.5" cy="84" r="2.5"/><circle cx="241.5" cy="84" r="2.5"/></g><circle cx="249.5" cy="84" r="2.5" fill="#345044"/>
    <text x="42" y="142" fill="white" font-size="14">显示手机号</text><rect x="271" y="126" width="43" height="23" rx="12" fill="#435363"/><circle cx="283" cy="137.5" r="9" fill="white"/>
    <text x="42" y="177" fill="white" font-size="14">显示信号</text><rect x="271" y="161" width="43" height="23" rx="12" fill="#35C96F"/><circle cx="302" cy="172.5" r="9" fill="white"/>
    """

    private static let endpointManagement = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#172B33"/>
    <text x="40" y="50" fill="#C3E7F5" font-size="15">同一设备 · 地址与配对信息</text>
    <g class="mode-a"><text x="42" y="90" fill="#ADC2CC" font-size="16">relay.example : 443</text><path d="M42 84H300" stroke="#FF7E7E" stroke-width="2"/></g>
    <text x="42" y="130" fill="white" font-size="16">relay.example : 9443</text>
    <g class="mode-b"><path d="M283 121l7 7 15-19" fill="none" stroke="#42D985" stroke-width="4"/><text x="42" y="90" fill="#42D985" font-size="14">新端口已验证 · 旧地址已替换</text></g>
    <text x="180" y="177" text-anchor="middle" fill="#C3E7F5" font-size="12">保留配对密钥与历史记录 · 示例地址</text>
    """

    private static let simSignals = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#172B33"/>
    <text x="42" y="51" fill="#C3E7F5" font-size="15">当前设备 · 分卡信号示意</text>
    <text x="30" y="99" fill="white" font-size="13">SIM 1 · 10086</text><text x="30" y="155" fill="white" font-size="13">SIM 2 · 10010</text>
    <g fill="#42D985"><rect x="160" y="88" width="17" height="8" rx="3"/><rect x="184" y="80" width="17" height="16" rx="3"/><rect x="208" y="72" width="17" height="24" rx="3"/><rect x="232" y="64" width="17" height="32" rx="3"/></g>
    <g fill="#6ECBF7"><rect x="160" y="144" width="17" height="8" rx="3"/><rect x="184" y="136" width="17" height="16" rx="3"/></g><g fill="#455962"><rect x="208" y="128" width="17" height="24" rx="3"/><rect x="232" y="120" width="17" height="32" rx="3"/></g>
    <text class="reveal" x="180" y="184" text-anchor="middle" fill="#C3E7F5" font-size="12">隐藏过期信号 · 已有号码继续保留</text>
    """

    private static let bluetoothRecovery = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#142535" stroke="#345970"/>
    <text x="180" y="49" text-anchor="middle" fill="#B2DEFA" font-size="13">VoBLE · 认证恢复后接听</text>
    <rect x="42" y="72" width="48" height="82" rx="12" fill="#214B67" stroke="#6ECBF7"/>
    <rect x="270" y="72" width="48" height="82" rx="12" fill="#214B67" stroke="#6ECBF7"/>
    <path class="route" d="M103 112h29l8-16 12 32 14-42 14 51 14-37 12 23 12-11h39" fill="none" stroke="#6ECBF7" stroke-width="3" stroke-linejoin="round"/>
    <circle class="pulse" cx="180" cy="166" r="5" fill="#40D985"/>
    <text x="180" y="190" text-anchor="middle" fill="white" font-size="12">接通前只收听 · 接通后再计时</text>
    """

    private static let smsReceipt = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#152D29" stroke="#386A57"/>
    <text x="42" y="49" fill="#A4DDC1" font-size="13">短信发送 · 回执示意</text>
    <rect x="43" y="65" width="207" height="44" rx="16" fill="#275B46"/>
    <text x="60" y="92" fill="white" font-size="15">发信内容保存在 iPhone</text>
    <path class="route" d="M68 126h211" stroke="#63E6A5" stroke-width="3" fill="none"/>
    <circle class="reveal" cx="285" cy="87" r="19" fill="#36C77B"/>
    <path d="M276 87l6 6 12-13" fill="none" stroke="white" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>
    <text class="reveal delayed" x="180" y="158" text-anchor="middle" fill="white" font-size="16">等待系统回执 → 确认已发送</text>
    <text x="180" y="183" text-anchor="middle" fill="#A4DDC1" font-size="12">结果未确认时不自动重发</text>
    """

    private static let audioBuffer = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#142535" stroke="#345970"/>
    <text x="40" y="52" fill="#A9D8EB" font-size="13">云端接收 · 缓冲示意</text>
    <path class="route" d="M40 80l12-12 12 24 12-24 12 24 12-12h220" fill="none" stroke="#59D8F3" stroke-width="3"/>
    <rect x="40" y="101" width="280" height="28" rx="9" fill="#243F51"/>
    <rect class="buffer-fill" x="42" y="103" width="276" height="24" rx="7" fill="#40BDE0"/>
    <text x="180" y="121" text-anchor="middle" fill="#061F2C" font-size="13" font-weight="700">720 ms</text>
    <text x="40" y="158" fill="white" font-size="14">自动</text>
    <text x="126" y="158" fill="white" font-size="14">稳定优先</text>
    <rect x="236" y="140" width="84" height="28" rx="14" fill="#1A687E"/>
    <text x="278" y="159" text-anchor="middle" fill="white" font-size="14">手动</text>
    <text x="180" y="186" text-anchor="middle" fill="#A9BFCF" font-size="11">更大缓冲，也带来更多等待</text>
    """

    private static let carrierAudio = """
    <rect x="32" y="18" width="296" height="184" rx="26" fill="#152D29" stroke="#386A57"/>
    <text x="56" y="51" fill="#A4DDC1" font-size="13">运营商接通前语音</text>
    <rect x="257" y="32" width="48" height="25" rx="13" fill="#32C975"/>
    <circle cx="292" cy="44.5" r="10" fill="white"/>
    <path class="route" d="M59 99h23l8-19 12 37 12-54 12 70 12-43 12 20 10-11h137" fill="none" stroke="#63E6A5" stroke-width="4" stroke-linejoin="round"/>
    <text class="reveal" x="180" y="159" text-anchor="middle" fill="white" font-size="19" font-weight="600">正在呼叫 · 尚未接通</text>
    <text x="180" y="183" text-anchor="middle" fill="#A4DDC1" font-size="12">只接收语音 · 麦克风未开启</text>
    """

    private static let secureNotifications = """
    <rect x="24" y="20" width="312" height="83" rx="22" fill="#182D42" stroke="#385876"/>
    <path d="M49 57v-9a9 9 0 0 1 18 0v9m-22 0h26v23H45z" fill="none" stroke="#6ECBF7" stroke-width="3" stroke-linejoin="round"/>
    <text x="89" y="52" fill="#6ECBF7" font-size="13">短信 · SIM 2 · 10010</text>
    <text x="89" y="78" fill="white" font-size="16">已协商端到端加密</text>
    <rect x="24" y="118" width="312" height="83" rx="22" fill="#32291E" stroke="#725339"/>
    <circle class="pulse" cx="58" cy="159" r="17" fill="#EF685B"/>
    <text x="58" y="165" text-anchor="middle" fill="white" font-size="18" font-weight="700">1</text>
    <text x="89" y="150" fill="#FFBD78" font-size="13">未接来电 · SIM 1 · 10086</text>
    <text x="89" y="177" fill="white" font-size="16">号码与来源，一目了然</text>
    """

    private static let u30Air = """
    <rect x="20" y="51" width="104" height="122" rx="25" fill="#172A3B" stroke="#42738C"/>
    <rect x="45" y="69" width="54" height="9" rx="4" fill="#304D63"/>
    <circle class="pulse" cx="72" cy="109" r="8" fill="#55DBF6"/>
    <text x="72" y="149" text-anchor="middle" fill="white" font-size="16" font-weight="700">U30Air</text>
    <path class="route" d="M132 109H224" stroke="#55DBF6" stroke-width="2"/>
    <rect x="151" y="91" width="54" height="35" rx="17" fill="#13394A"/>
    <path d="M170 108l6 6 12-13" fill="none" stroke="#55DBF6" stroke-width="3" stroke-linecap="round"/>
    <rect x="233" y="20" width="107" height="177" rx="23" fill="#182233" stroke="#54677C"/>
    <rect x="269" y="31" width="35" height="7" rx="4" fill="#526178"/>
    <text x="286" y="66" text-anchor="middle" fill="white" font-size="16" font-weight="700">AirSIM</text>
    <g class="reveal"><rect x="247" y="83" width="79" height="37" rx="12" fill="#164458"/>
    <text x="286" y="107" text-anchor="middle" fill="#69DFF5" font-size="14">通话</text></g>
    <g class="reveal delayed"><rect x="247" y="129" width="79" height="37" rx="12" fill="#233D57"/>
    <text x="286" y="153" text-anchor="middle" fill="#A9D3FF" font-size="14">短信</text></g>
    <text x="125" y="211" text-anchor="middle" fill="#B5C5D8" font-size="11">连接示意 · 需兼容设备端</text>
    """

    private static let widgetSummary = """
    <rect x="14" y="18" width="332" height="182" rx="28" fill="#F4F8FC"/>
    <rect x="32" y="35" width="42" height="42" rx="13" fill="#DCEEFF"/>
    <path d="M43 46q-4 12 17 22l6-7-8-5-4 4-6-7 3-4z" fill="#008BEE"/>
    <text x="85" y="53" fill="#152238" font-size="17" font-weight="700">Galaxy</text>
    <circle cx="89" cy="69" r="3" fill="#279D56"/>
    <text x="99" y="73" fill="#5B697B" font-size="11">最近在线</text>
    <rect x="272" y="43" width="23" height="12" rx="3" fill="#2AC466"/>
    <rect x="296" y="47" width="2" height="4" rx="1" fill="#2AC466"/>
    <text x="270" y="73" fill="#152238" font-size="12">82%</text>
    <path d="M33 91H327" stroke="#D8E1EA"/>
    <text x="33" y="112" fill="#64748B" font-size="10">设备</text>
    <text x="33" y="132" fill="#0064CC" font-size="14" font-weight="600">Galaxy ↻</text>
    <text x="195" y="112" fill="#64748B" font-size="10">连接模式</text>
    <text class="mode-a" x="195" y="132" fill="#0064CC" font-size="14" font-weight="600">VoWLAN ↻</text>
    <text class="mode-b" x="195" y="132" fill="#0064CC" font-size="14" font-weight="600">自动 ↻</text>
    <text x="33" y="158" fill="#152238" font-size="11" font-weight="600">最近通话</text>
    <text x="33" y="180" fill="#64748B" font-size="11">138 •••• 6028</text>
    <text x="195" y="158" fill="#152238" font-size="11" font-weight="600">最近短信</text>
    <text x="195" y="180" fill="#64748B" font-size="11">我已经到家了。</text>
    <text x="180" y="216" text-anchor="middle" fill="#B5C5D8" font-size="10">示意数据 · 刷新由系统调度</text>
    """

    private static let publicTLS = """
    <rect x="26" y="18" width="308" height="44" rx="15" fill="#193453" stroke="#4278AA"/>
    <path d="M45 37v-5a5 5 0 0 1 10 0v5M43 37h14v12H43z" fill="none" stroke="#74BDFF" stroke-width="2"/>
    <text x="69" y="45" fill="#D8EBFF" font-size="15">https://phone.example.com</text>
    <rect x="18" y="101" width="78" height="58" rx="16" fill="#182A40" stroke="#42627F"/>
    <text x="57" y="135" text-anchor="middle" fill="white" font-size="15">iPhone</text>
    <path class="route" d="M101 130H134M226 130H259" stroke="#64B6FF" stroke-width="2"/>
    <rect x="139" y="91" width="82" height="78" rx="18" fill="#163D66" stroke="#4D9FE8"/>
    <text x="180" y="123" text-anchor="middle" fill="#A6D7FF" font-size="15" font-weight="700">TLS</text>
    <text x="180" y="146" text-anchor="middle" fill="#D8EBFF" font-size="12">自建网关</text>
    <rect x="264" y="101" width="78" height="58" rx="16" fill="#182A40" stroke="#42627F"/>
    <text x="303" y="135" text-anchor="middle" fill="white" font-size="15">安卓</text>
    <text x="180" y="191" text-anchor="middle" fill="#9DCFFF" font-size="12">首次配对 · 控制 · 音频</text>
    <text x="180" y="214" text-anchor="middle" fill="#B5C5D8" font-size="10">试验性 · 需自行部署可入站网关</text>
    """

    private static let unreadBadges = """
    <rect x="18" y="16" width="324" height="184" rx="25" fill="#182233" stroke="#3B485D"/>
    <rect x="33" y="33" width="294" height="52" rx="13" fill="#243148"/>
    <circle class="pulse" cx="47" cy="59" r="4" fill="#FF625A"/>
    <text x="61" y="54" fill="white" font-size="14" font-weight="600">未接来电</text>
    <text x="61" y="74" fill="#B8C6DA" font-size="11">138 •••• 6028</text>
    <rect x="33" y="94" width="294" height="52" rx="13" fill="#243148"/>
    <circle class="pulse delayed" cx="47" cy="120" r="4" fill="#FF625A"/>
    <text x="61" y="115" fill="white" font-size="14" font-weight="600">未读短信</text>
    <text x="61" y="135" fill="#B8C6DA" font-size="11">我已经到家了。</text>
    <text x="98" y="182" text-anchor="middle" fill="#A5CFFF" font-size="14">最近</text>
    <g class="pulse"><rect x="115" y="159" width="20" height="20" rx="10" fill="#FF453A"/>
    <text x="125" y="173" text-anchor="middle" fill="white" font-size="12" font-weight="700">2</text></g>
    <text x="244" y="182" text-anchor="middle" fill="#A5CFFF" font-size="14">短信</text>
    <g class="pulse delayed"><rect x="261" y="159" width="20" height="20" rx="10" fill="#FF453A"/>
    <text x="271" y="173" text-anchor="middle" fill="white" font-size="12" font-weight="700">3</text></g>
    <text x="180" y="216" text-anchor="middle" fill="#B5C5D8" font-size="10">示意数据 · 数字角标与记录标记</text>
    """
}


struct AndroidStandaloneDownloadView: View {
    @ObservedObject var updates: AppUpdateController
    var announcement: AndroidStandaloneRelease? = nil
    @State private var copied = false
    private var release: AndroidStandaloneRelease? { announcement ?? updates.latestAndroidRelease }
    private var downloadURL: URL { release?.download ?? AndroidStandaloneReleasePolicy.latestPage }

    var body: some View {
        List {
            Section {
                Label("AirSIM Android Standalone", systemImage: "iphone.and.arrow.right.inward")
                    .font(.headline)
                Text("在安卓手机上安装独立版，再返回 AirSIM 完成配对。")
                if let release { LabeledContent("正式发布版本", value: release.version) }
                Text(updates.androidStatus).font(.footnote).foregroundStyle(.secondary)
            } header: { Text(announcement == nil ? "安卓端下载" : "安卓新版已发布") }
            Section {
                AndroidDownloadQRCodeView(url: downloadURL, isDirectDownload: release != nil)
                    .id(downloadURL)
            } header: { Text("安卓手机扫码下载") }
            Section {
                Link(destination: downloadURL) {
                    Label(release == nil ? "打开 GitHub 最新发布页" : "下载 Standalone APK", systemImage: "arrow.down.circle")
                }
                Button {
                    UIPasteboard.general.url = downloadURL
                    copied = true
                } label: {
                    Label(copied ? "已复制下载地址" : "复制下载地址", systemImage: "doc.on.doc")
                }
                ShareLink(item: downloadURL) { Label("分享给安卓手机", systemImage: "square.and.arrow.up") }
                if let release { Link("查看此版本发布说明", destination: release.page) }
                Text("APK 需要在安卓手机上打开安装。请先对照安卓端的当前版本，测试版可能高于公开版本。发布页中请选择文件名含 Standalone 的 APK。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("提醒安卓端新版本", isOn: Binding(get: { updates.androidRemindersEnabled },
                    set: { updates.setAndroidReminders($0) }))
                Button(updates.androidChecking ? "正在检查安卓更新…" : "检查安卓更新") {
                    Task { await updates.checkAndroid(manual: true) }
                }.disabled(updates.androidChecking)
                if announcement == nil, let pending = updates.pendingAndroidRelease {
                    Button("此版本已知晓") { updates.acknowledgeAndroidRelease(pending) }
                }
            } footer: {
                Text("打开或回到 AirSIM 时检查 GitHub 正式 Release，自动检查最多每天一次，同一版本只提醒一次。此提示不代表已核实每台安卓手机的安装版本；不会自动安装。")
            }
        }
        .navigationTitle("安卓下载与更新")
        .navigationBarTitleDisplayMode(.inline)
        .task { await updates.checkAndroid(manual: false) }
        .onChange(of: downloadURL) { _ in copied = false }
    }
}


/// Local rendering keeps the encoded address identical to the download/share actions.
/// Integer scaling and a white quiet zone keep the code scannable in either theme.
enum AndroidDownloadQRCode {
    static func image(for url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

private struct AndroidDownloadQRCodeView: View {
    let url: URL
    let isDirectDownload: Bool
    @State private var code: CGImage?
    @State private var rendered = false

    var body: some View {
        VStack(spacing: 12) {
            if let code {
                Image(decorative: code, scale: 1)
                    .resizable()
                    .interpolation(.none)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 240)
                    .padding(20)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityHidden(true)
            } else if rendered {
                Label("二维码暂时无法生成，请使用下方下载地址。", systemImage: "qrcode")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("正在生成二维码…")
                    .frame(height: 240)
            }
            Text(isDirectDownload ? "用安卓手机相机或扫码工具扫描，下载 Standalone APK。"
                                  : "扫码打开 GitHub 最新发布页，选择 Standalone APK 下载。")
                .font(.subheadline)
                .multilineTextAlignment(.center)
            Text("如果扫码工具无法下载，请选择在浏览器中打开。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .task(id: url) {
            code = AndroidDownloadQRCode.image(for: url)
            rendered = true
        }
    }
}
