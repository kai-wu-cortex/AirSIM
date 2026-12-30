import SwiftUI
import UIKit

/// The two native bars belong to different tab controllers. Only their glass
/// needs to travel between the endpoints. Page selection stays instantaneous.
struct PhoneTabExchange {
    static let duration: TimeInterval = 0.34
    let id = UUID()
    let destination: PhoneTab
    let communicationTab: PhoneTab
    private let origin: Sample
    private var startedAt: Date?

    init?(from: PhoneTab, to: PhoneTab, previous: Self? = nil, now: Date = Date()) {
        guard from.isProminent != to.isProminent else { return nil }
        destination = to
        communicationTab = to.isProminent ? from : to
        if let previous, previous.destination == from {
            origin = previous.sample(at: now)
        } else {
            origin = Sample(position: from.isProminent ? 1 : 0, velocity: 0,
                            press: to.isProminent ? 1 : -1)
        }
    }

    mutating func start(at instant: Date = Date()) {
        if startedAt == nil { startedAt = instant }
    }

    func sample(at instant: Date) -> Sample {
        guard let startedAt else { return origin }
        let elapsed = max(0, instant.timeIntervalSince(startedAt))
        let target: Double = destination.isProminent ? 1 : 0
        guard #available(iOS 17, *), elapsed < Self.duration else {
            return Sample(position: target, velocity: 0)
        }
        let spring = Spring(response: 0.31, dampingRatio: 0.74)
        let delta = target - origin.position
        let release = max(0, 1 - elapsed / 0.06)
        return Sample(
            position: origin.position + spring.value(target: delta, initialVelocity: origin.velocity, time: elapsed),
            velocity: spring.velocity(target: delta, initialVelocity: origin.velocity, time: elapsed),
            press: origin.press * release * release
        )
    }

    struct Sample {
        static let diameter: CGFloat = 62
        static let restingGap: CGFloat = 8
        // 0 = communication capsule + Settings, 1 = Home + settings capsule.
        let position: Double
        let velocity: Double
        var press: Double = 0
        var fraction: CGFloat { min(1, max(0, position)) }
        var gap: CGFloat { Self.restingGap - 24 * fraction * (1 - fraction) }

        static func groupWidth(available: CGFloat) -> CGFloat {
            max(0, available - diameter - restingGap)
        }

        // The system has already magnified the prominent tab under the finger.
        // Pick it up at release size instead of flashing a resting circle first.
        func pressScale(leading: Bool, available: CGFloat) -> CGFloat {
            let pressure = max(0, leading ? -press : press)
            let span = max(1, width(leading: leading, available: available))
            return 1 + min(0.21 * pressure, 2 * (gap - 1) / span)
        }

        func width(leading: Bool, available: CGFloat) -> CGFloat {
            let diameter = min(Self.diameter, max(0, (available - gap) / 2))
            let span = max(0, available - gap - 2 * diameter)
            return diameter + span * (leading ? 1 - fraction : fraction)
        }

        func height(leading: Bool) -> CGFloat {
            // Let the expanding control lift and the new circle recoil without
            // letting the two surfaces cross or scaling the text horizontally.
            let lift = min(1, max(0, (leading ? -velocity : velocity) / 9))
            let recoil = max(0, leading ? position - 1 : -position)
            return Self.diameter + 7 * lift + 82 * recoil
        }

        var settingsOpacity: Double {
            let t = min(1, max(0, (fraction - 0.19) / 0.62))
            return t * t * (3 - 2 * t)
        }
    }
}

#if compiler(>=6.4)
@available(iOS 27, *)
struct PhoneTabExchangeView: View {
    let exchange: PhoneTabExchange
    let section: AirSIMSettingsTab
    let accent: Color
    let badge: (PhoneTab) -> String?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation) { clock in
                let frame = exchange.sample(at: clock.date)
                GlassEffectContainer(spacing: 1) {
                    HStack(spacing: frame.gap) {
                        surface(leading: true, frame: frame, width: proxy.size.width)
                        surface(leading: false, frame: frame, width: proxy.size.width)
                    }
                }
                .frame(height: PhoneTabExchange.Sample.diameter)
                .transaction { $0.animation = nil }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 21)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func surface(leading: Bool, frame: PhoneTabExchange.Sample, width: CGFloat) -> some View {
        let groupOpacity = leading ? 1 - frame.settingsOpacity : frame.settingsOpacity
        let diameter = PhoneTabExchange.Sample.diameter
        let groupWidth = PhoneTabExchange.Sample.groupWidth(available: width)
        let itemCount = leading ? PhoneTab.allCases.count - 1 : AirSIMSettingsTab.allCases.count - 1
        let firstCenter = 8 + (groupWidth - 16) / (2 * CGFloat(itemCount))
        let showsHome = frame.fraction >= 0.47
        // The rows stay pinned to the outer edges. Reveal the next item as the
        // seam passes it, instead of squeezing four labels into a shrinking pill.
        return Color.clear.frame(width: frame.width(leading: leading, available: width),
                                 height: frame.height(leading: leading))
        .overlay(alignment: leading ? .leading : .trailing) {
            if groupOpacity > 0 {
                HStack(spacing: 0) {
                    if leading {
                        ForEach(PhoneTab.allCases.filter { !$0.isProminent }) { tab in
                            let selected = tab == exchange.communicationTab
                            item(tab.tabImage(selected: selected), L10n.t(tab.tabTitle), selected, badge(tab))
                                .opacity(tab == .dial && showsHome ? 0 : 1)
                        }
                    } else {
                        ForEach(AirSIMSettingsTab.allCases.filter { $0 != .home }) { tab in
                            item(tab.tabImage(selected: tab == section), tab.title, tab == section, nil)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: groupWidth)
                .opacity(groupOpacity)
            }
        }
        .overlay(alignment: .leading) {
            if leading ? showsHome : groupOpacity < 1 {
                let icon = leading
                    ? AirSIMSettingsTab.home.tabImage(selected: false, embeddedTitle: AirSIMSettingsTab.home.title)
                    : PhoneTab.settings.tabImage(selected: false, embeddedTitle: L10n.t(PhoneTab.settings.tabTitle))
                Image(uiImage: icon)
                    .frame(width: diameter, height: diameter)
                    .padding(.leading, (firstCenter - diameter / 2) * (leading ? 1 - frame.fraction : frame.fraction))
                    .foregroundStyle(.primary)
                    .opacity(leading ? frame.settingsOpacity : max(0, 1 - 2 * groupOpacity))
            }
        }
        .clipShape(Capsule())
        .glassEffect(.regular, in: Capsule())
        .scaleEffect(frame.pressScale(leading: leading, available: width))
    }

    private func item(_ icon: UIImage, _ title: String, _ selected: Bool, _ count: String?) -> some View {
        VStack(spacing: 1) {
            Image(uiImage: icon)
                .frame(height: 26)
                .overlay(alignment: .topTrailing) {
                    if let count {
                        Text(verbatim: count)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(.red, in: Capsule())
                            .fixedSize()
                            .offset(x: 14, y: -6)
                    }
                }
            Text(verbatim: title)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
        }
        .foregroundStyle(selected ? accent : Color.primary)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 54, maxHeight: 54)
        .background {
            if selected {
                Capsule().fill(.black.opacity(colorScheme == .dark ? 0.55 : 0.08))
                    .padding(.horizontal, -4)
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var phoneTabExchangeID: UUID?
}

/// Keep both real tab bars in the layout and accessibility tree throughout.
/// Move just the presentation layer below the bottom edge. Animating its
/// opacity leaves the system backdrop refracting the new glass underneath.
/// It expires even if UIKit detaches a tab in the middle of a handoff.
struct PhoneTabBarHandoff: View {
    @Environment(\.phoneTabExchangeID) private var exchangeID
    var body: some View {
        if let exchangeID {
            TabBarCover().id(exchangeID).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct TabBarCover: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.cover() }
    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) { controller.uncover() }

    final class Controller: UIViewController {
        private let key = "AirSIM.tabExchange." + UUID().uuidString
        private weak var covered: UITabBar?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil { cover() } else { uncover() }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            cover()
        }

        func cover() {
            guard let bar = tabBarController?.tabBar, bar !== covered else { return }
            uncover()
            let offset = max(200, 2 * bar.bounds.height)
            let hold = CABasicAnimation(keyPath: "transform.translation.y")
            hold.fromValue = offset
            hold.toValue = offset
            hold.duration = PhoneTabExchange.duration + 0.25
            bar.layer.add(hold, forKey: key)
            covered = bar
        }

        func uncover() {
            covered?.layer.removeAnimation(forKey: key)
            covered = nil
        }
    }
}
#endif
