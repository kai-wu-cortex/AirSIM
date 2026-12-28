import SwiftUI

/// Recognition only affects presentation. Never infer a hardware brand from a local alias,
/// a transport address or an unverified Bonjour display name.
enum DeviceBrand: String, CaseIterable, Sendable {
    case xiaomi, samsung, huawei, honor, oppo, vivo, oneplus, google, sony, motorola
    case meizu, asus, lenovo, nokia, htc, lg, realme, zte, hotspot, phone

    static func resolve(manufacturer: String?, model: String?, reportedName: String) -> Self {
        for source in [manufacturer, model, reportedName].compactMap({ $0 }) {
            let name = source.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber || $0 == "的" })
            for token in words {
                if ["u30", "mu300", "f50", "f50pro"].contains(token) { return .hotspot }
                // Some offline names join the brand and model number, e.g. Redmi9.
                let word = token.prefix(while: \.isLetter)
                switch word {
                case "xiaomi", "redmi", "poco", "小米", "红米", "紅米": return .xiaomi
                case "samsung", "galaxy", "三星": return .samsung
                case "huawei", "华为", "華為": return .huawei
                case "honor", "荣耀", "榮耀": return .honor
                case "oneplus", "一加": return .oneplus
                case "google", "pixel", "谷歌": return .google
                case "motorola", "moto", "摩托罗拉": return .motorola
                case "sony", "xperia", "索尼": return .sony
                case "vivo", "iqoo": return .vivo
                case "asus", "华硕", "華碩": return .asus
                case "meizu", "魅族": return .meizu
                case "lenovo", "联想", "聯想": return .lenovo
                case "realme", "真我": return .realme
                case "zte", "中兴", "中興": return .zte
                case "oppo", "nokia", "htc", "lg": return Self(rawValue: String(word)) ?? .phone
                default: break
                }
            }
            if name.hasPrefix("sm-") { return .samsung }
            if name.hasPrefix("rmx"), name.dropFirst(3).first?.isNumber == true { return .realme }
        }
        return .phone
    }

    // SVGs from https://github.com/simple-icons/simple-icons/tree/16.41.0/icons
    // (CC0-1.0). Wordmarks and symbols identify the paired hardware only.
    var assetName: String? {
        switch self {
        case .realme, .zte, .hotspot, .phone: return nil
        default: return "DeviceBrand-" + rawValue
        }
    }

    fileprivate var color: Color {
        switch self {
        case .xiaomi: return Color(red: 1, green: 0.41, blue: 0)
        case .samsung: return Color(red: 0.08, green: 0.16, blue: 0.63)
        case .huawei, .oneplus, .lenovo: return Color(red: 0.82, green: 0.04, blue: 0.12)
        case .oppo, .htc: return Color(red: 0.02, green: 0.43, blue: 0.27)
        case .realme: return Color(red: 1, green: 0.79, blue: 0)
        case .motorola, .lg: return Color(red: 0.69, green: 0.01, blue: 0.24)
        case .honor, .sony, .asus: return Color(white: 0.12)
        case .phone, .hotspot: return Color(uiColor: .tertiarySystemFill)
        default: return Color(red: 0.15, green: 0.34, blue: 0.86)
        }
    }
}

struct DeviceBrandMark: View {
    static let listSize: CGFloat = 38
    static let featuredSize: CGFloat = 48

    let brand: DeviceBrand
    let size: CGFloat

    private var scale: CGFloat {
        switch brand {
        case .xiaomi: return 1
        case .oneplus, .google, .huawei, .motorola: return 0.62
        default: return 0.84
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(brand == .xiaomi ? Color.white : brand.color)
                // Xiaomi's asset includes its own silhouette. Only back the cutout.
                .padding(brand == .xiaomi ? size * 0.12 : 0)
            if let asset = brand.assetName {
                Image(asset).renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(brand == .xiaomi ? brand.color : Color.white)
                    .frame(width: size * scale, height: size * scale)
            } else if brand == .realme || brand == .zte {
                Text(verbatim: brand == .realme ? "realme" : "ZTE")
                    .font(.system(size: size * (brand == .realme ? 0.23 : 0.32), weight: .bold))
                    .foregroundStyle(brand == .realme ? Color.black : Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: size * scale)
            } else {
                Image(systemName: brand == .hotspot ? "wifi.router.fill" : "smartphone")
                    .font(.system(size: size * 0.49, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
