import SwiftUI

struct SponsorView: View {
    @StateObject private var saver = SponsorPhotoSaver()
    private var english: Bool { L10n.effectiveLanguage == .en }

    var body: some View {
        SponsorContent(code: SponsorCode.bundled, english: english, saver: saver)
            .navigationTitle(L10n.t("赞助 AirSIM"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct SponsorContent: View {
    let code: SponsorCode?
    let english: Bool
    @ObservedObject var saver: SponsorPhotoSaver

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    Image(systemName: "heart.fill")
                        .font(.title)
                        .foregroundStyle(.pink.gradient)
                        .accessibilityHidden(true)
                    Text(english ? "Thank you for supporting AirSIM" : "谢谢你支持 AirSIM")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(english
                         ? "Give any amount you like. All features are available with or without a gift."
                         : "赞助完全自愿，金额由你决定。所有功能均可照常使用。")
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.68))
                }
                if let code {
                    Image(code.image, scale: 1, label: Text(english ? "WeChat QR code for 小吴" : "小吴的微信收款码"))
                        .resizable()
                        .interpolation(.none)
                        .scaledToFit()
                        .frame(maxWidth: 276)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .accessibilityIdentifier("sponsor.code")

                    Text(instructions)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("sponsor.instructions")

                    VStack(spacing: 4) {
                        Button {
                            Task { await saver.save(code) }
                        } label: {
                            if saver.state == .saving {
                                ProgressView()
                                    .tint(.white)
                                    .accessibilityLabel(english ? "Saving" : "正在保存")
                            } else if saver.state == .saved {
                                Label(english ? "Saved to Photos" : "已保存到相册", systemImage: "checkmark")
                            } else {
                                Label(english ? "Save to Photos" : "保存到相册", systemImage: "square.and.arrow.down")
                            }
                        }
                        .buttonStyle(AirSIMActionButtonStyle())
                        .disabled(saver.state == .saving || saver.state == .saved)
                        .accessibilityIdentifier("sponsor.save")

                        ShareLink(item: code.url) {
                            Label(english ? "Share QR code" : "分享收款码", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sponsor.share")
                    }
                } else {
                    Label(english ? "The WeChat QR code is unavailable." : "微信收款码暂时无法显示。",
                          systemImage: "exclamationmark.triangle")
                        .accessibilityIdentifier("sponsor.unavailable")
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 370)
            .padding(22)
            .frame(maxWidth: .infinity)
        }
    }

    private var instructions: String {
        switch saver.state {
        case .idle, .saving:
            return english
                ? "Scan with WeChat, or save the code and select it in WeChat’s scanner. Check that the recipient is 小吴."
                : "用微信扫码，或保存后在微信「扫一扫 → 相册」中选择。请核对收款人「小吴」。"
        case .saved:
            return english
                ? "In WeChat, open Scan → Album and choose the saved code. Check that the recipient is 小吴."
                : "打开微信「扫一扫 → 相册」，选择刚保存的图片。请核对收款人「小吴」。"
        case .denied:
            return english
                ? "Allow AirSIM to add photos in Settings, or share the QR code to another device."
                : "请在系统设置中允许 AirSIM 添加照片，或将收款码分享到另一台设备。"
        case .failed:
            return english
                ? "Couldn’t save the image. Try again or share the QR code."
                : "图片保存失败，请重试或使用「分享收款码」。"
        }
    }
}
