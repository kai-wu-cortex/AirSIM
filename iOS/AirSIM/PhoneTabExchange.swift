import SwiftUI
import UIKit

/// The two native bars belong to different tab controllers. Only their glass
/// needs to travel between the endpoints. Page selection stays instantaneous.
struct PhoneTabExchange {
    static let duration: TimeInterval = 0.34
    static let presentationTimeout: TimeInterval = 1
    // On the open Duo the system centers the same two capsules in a wider
    // window. The side rail is independent of the horizontal size class.
    static let bottomBarMaximumWidth: CGFloat = 400
    static let bottomBarMargin: CGFloat = 20

    static func bottomBarWidth(in width: CGFloat) -> CGFloat {
        min(bottomBarMaximumWidth, max(0, width - 2 * bottomBarMargin))
    }

    static func stackedLabels(verticalBars: Bool, compactHeight: Bool) -> Bool {
        !verticalBars && !compactHeight
    }
    let id = UUID()
    let destination: PhoneTab
    let communicationTab: PhoneTab
    private let origin: Sample
    private(set) var startedAt: Date?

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

        // Unlike the bottom bar, the five side buttons share one surface at
        // rest. The seam opens during the exchange and closes at either end.
        func railSeam(in size: CGSize) -> (center: CGFloat, gap: CGFloat) {
            let gap = min(8, size.width / 6) * 4 * fraction * (1 - fraction)
            return (size.height * (1 - fraction), gap)
        }

        // The symbols change in a wave, but there is only one selection lens.
        // Driving each slot independently could light two buttons or none.
        func railSelection(from: CGRect, to: CGRect) -> CGRect {
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * fraction }
            return CGRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY),
                          width: mix(from.width, to.width), height: mix(from.height, to.height))
        }
    }
}

#if compiler(>=6.4)
@available(iOS 27, *)
struct PhoneTabExchangeView: View {
    let exchange: PhoneTabExchange
    let vertical: Bool
    let section: AirSIMSettingsTab
    let accent: Color
    let badge: (PhoneTab) -> String?
    let onRailPresented: () -> Void
    let onRailUnavailable: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if vertical {
            SideTabExchange(onUnavailable: onRailUnavailable) { size, items in
                TimelineView(.animation) { clock in
                    rail(frame: exchange.sample(at: clock.date), size: size, items: items)
                        .onChange(of: clock.date) {
                            if exchange.startedAt == nil { onRailPresented() }
                        }
                }
            }
            .ignoresSafeArea(.container)
        } else {
            bottomBar
        }
    }

    private var bottomBar: some View {
        GeometryReader { proxy in
            let width = PhoneTabExchange.bottomBarWidth(in: proxy.size.width)
            TimelineView(.animation) { clock in
                let frame = exchange.sample(at: clock.date)
                GlassEffectContainer(spacing: 1) {
                    HStack(spacing: frame.gap) {
                        surface(leading: true, frame: frame, width: width)
                        surface(leading: false, frame: frame, width: width)
                    }
                }
                .frame(height: PhoneTabExchange.Sample.diameter)
                .transaction { $0.animation = nil }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .padding(.bottom, 21)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func rail(frame: PhoneTabExchange.Sample, size: CGSize, items: [CGRect]) -> some View {
        let seam = frame.railSeam(in: size)
        let primary = PhoneTab.allCases
        let settings = AirSIMSettingsTab.allCases
        let start = primary.firstIndex(of: exchange.communicationTab) ?? 0
        let end = settings.firstIndex(of: section) ?? 0
        let lens = frame.railSelection(from: items[start], to: items[end])
        return ZStack {
            GlassEffectContainer(spacing: 10) {
                ZStack {
                    ForEach([true, false], id: \.self) { top in
                        let length = top ? seam.center : size.height - seam.center
                        // Nest the departing circle inside the longer capsule
                        // at rest. Never flatten it into a horizontal sliver.
                        Color.clear
                            .frame(width: size.width, height: max(size.width, length - seam.gap / 2))
                            .glassEffect(.regular, in: Capsule())
                            .scaleEffect(x: frame.height(leading: top) / PhoneTabExchange.Sample.diameter,
                                         y: 1)
                            .frame(height: size.height, alignment: top ? .top : .bottom)
                    }
                }
            }
            Capsule().fill(.black.opacity(colorScheme == .dark ? 0.55 : 0.08))
                .frame(width: lens.width, height: lens.height)
                .position(x: lens.midX, y: lens.midY)
            // Keep the symbols upright. Each slot exchanges its contents as the
            // seam passes, with Home and Settings at the two stationary ends.
            ForEach(primary.indices, id: \.self) { index in
                let rect = items[index]
                let progress = min(1, max(0, frame.fraction * CGFloat(items.count) - CGFloat(items.count - 1 - index)))
                let tab = primary[index]
                let setting = settings[index]
                let selected = (progress < 0.5 ? index == start : index == end)
                    && abs(rect.midY - lens.midY) < rect.height / 2
                let symbol = progress < 0.5 ? tab.tabImage(selected: selected) : setting.tabImage(selected: selected)
                Image(uiImage: symbol)
                    .foregroundStyle(selected ? accent : Color.primary)
                    .frame(width: rect.width, height: rect.height)
                    .overlay(alignment: .topTrailing) {
                        if progress < 0.5, let count = badge(tab) {
                            badgeView(count).offset(x: 4, y: 2)
                        }
                    }
                    .scaleEffect(0.72 + 0.56 * abs(progress - 0.5))
                    .opacity(min(1, abs(progress - 0.5) * 3))
                    .position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(width: size.width, height: size.height)
        .transaction { $0.animation = nil }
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
                        badgeView(count).offset(x: 14, y: -6)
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

    private func badgeView(_ count: String) -> some View {
        Text(verbatim: count)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .frame(minWidth: 18, minHeight: 18)
            .background(.red, in: Capsule())
            .fixedSize()
    }
}

// A vertical UITabBar spans the full edge, but UIKit hosts its visible buttons
// separately. Only cover a verified group of five native tab controls. If the
// rail can't be measured, keep the system's immediate switch.
@available(iOS 27, *)
private struct SideTabExchange<Content: View>: UIViewControllerRepresentable {
    let onUnavailable: () -> Void
    let content: (CGSize, [CGRect]) -> Content

    func makeUIViewController(context: Context) -> Overlay {
        let overlay = Overlay()
        overlay.view.backgroundColor = .clear
        overlay.view.isUserInteractionEnabled = false
        overlay.view.accessibilityElementsHidden = true
        return overlay
    }

    func updateUIViewController(_ controller: Overlay, context: Context) {
        controller.content = content
        controller.onUnavailable = onUnavailable
        controller.view.setNeedsLayout()
    }

    static func dismantleUIViewController(_ controller: Overlay, coordinator: ()) {
        controller.content = nil
        controller.onUnavailable = nil
        controller.restore()
    }

    final class Overlay: UIViewController {
        private let key = "AirSIM.sideExchange." + UUID().uuidString
        private weak var covered: UIView?
        private var artwork: UIHostingController<Content>?
        private var renderedSize: CGSize?
        private var renderedItems: [CGRect] = []
        private var retries = 2
        private var retryPending = false
        var onUnavailable: (() -> Void)?
        var content: ((CGSize, [CGRect]) -> Content)? {
            didSet { renderedSize = nil }
        }

        private func rail(in window: UIWindow, x: CGFloat, width: CGFloat) -> (UIView, [CGRect])? {
            // The initially hit view may be an icon, the selection lens, or
            // the button. Only consider groups entirely inside the side inset.
            let bottom = window.bounds.maxY - max(window.safeAreaInsets.bottom, 44)
            for offset: CGFloat in [0, 64, 128] {
                var target = window.hitTest(CGPoint(x: x, y: bottom - offset), with: nil)
                while let view = target, !(view is UIControl) { target = view.superview }
                guard let group = target?.superview,
                      group.bounds.width <= width, group.bounds.height > 3 * group.bounds.width,
                      abs(group.convert(group.bounds, to: window).midX - x) + group.bounds.width / 2 <= width / 2
                else { continue }
                let items = group.subviews.compactMap { $0 as? UIControl }.map(\.frame).sorted { $0.midY < $1.midY }
                guard items.count == PhoneTab.allCases.count, items.count == AirSIMSettingsTab.allCases.count,
                      items.allSatisfy({ group.bounds.contains($0) && $0.width >= 44 && $0.height >= 44 }),
                      zip(items, items.dropFirst()).allSatisfy({ $1.midY - $0.midY >= 44 }) else { continue }
                return (group, items)
            }
            return nil
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard let window = view.window, let content else { return }
            let safe = window.safeAreaInsets
            let edgeWidth = max(safe.left, safe.right)
            let onRight = safe.right > safe.left
            let x = onRight ? window.bounds.maxX - edgeWidth / 2 : edgeWidth / 2
            guard edgeWidth > 0, let (group, items) = rail(in: window, x: x, width: edgeWidth) else {
                restore()
                guard !retryPending else { return }
                retryPending = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in
                    guard let self else { return }
                    self.retryPending = false
                    guard self.covered == nil, self.content != nil else { return }
                    guard self.retries > 0 else { self.onUnavailable?(); return }
                    self.retries -= 1
                    self.view.setNeedsLayout()
                }
                return
            }
            let rect = group.convert(group.bounds, to: view)
            var surface = group
            while let parent = surface.superview, parent.bounds.size == group.bounds.size {
                surface = parent
            }
            // The measured native frame already lies inside the system rail.
            // Applying the window's safe area again shifts the 48pt artwork
            // inward by half its width and changes its vertical center.
            if renderedSize != rect.size || renderedItems != items {
                renderedSize = rect.size
                renderedItems = items
                let root = content(rect.size, items)
                if let artwork {
                    artwork.rootView = root
                } else {
                    let host = UIHostingController(rootView: root)
                    host.safeAreaRegions = []
                    host.view.backgroundColor = .clear
                    addChild(host)
                    view.addSubview(host.view)
                    host.didMove(toParent: self)
                    artwork = host
                }
            }
            UIView.performWithoutAnimation {
                artwork?.view.frame = rect
                artwork?.view.isHidden = false
            }
            guard surface !== covered else { return }
            covered?.layer.removeAnimation(forKey: key)
            let hold = CABasicAnimation(keyPath: "transform.translation.x")
            hold.fromValue = onRight ? 2 * edgeWidth : -2 * edgeWidth
            hold.toValue = hold.fromValue
            hold.duration = PhoneTabExchange.presentationTimeout + PhoneTabExchange.duration + 0.25
            surface.layer.add(hold, forKey: key)
            covered = surface
        }

        func restore() {
            covered?.layer.removeAnimation(forKey: key)
            covered = nil
            artwork?.view.isHidden = true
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
