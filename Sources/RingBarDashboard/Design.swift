import SwiftUI
import RingBarCore

extension EnvironmentValues {
    @Entry var dashboardStill = false
}

extension Color {
    init(hex n: Int) {
        self.init(.sRGB, red: Double(n >> 16 & 255) / 255, green: Double(n >> 8 & 255) / 255,
                  blue: Double(n & 255) / 255, opacity: 1)
    }
}

struct Palette {
    let dark: Bool
    var paper: Color { Color(hex: dark ? 0x1D212D : 0xFFFFFF) }
    var canvas: Color { Color(hex: dark ? 0x131620 : 0xF5F6FA) }
    var side: Color { Color(hex: dark ? 0x191C27 : 0xEDEFF6) }
    var text: Color { Color(hex: dark ? 0xF3F5FC : 0x181D30) }
    var muted: Color { Color(hex: dark ? 0xAFB7CE : 0x58637A) }
    var line: Color { text.opacity(dark ? 0.105 : 0.09) }
    var positive: Color { Color(hex: dark ? 0x58E2BB : 0x00745B) }
    var alert: Color { Color(hex: dark ? 0xFF8496 : 0xBD2848) }
    var amber: Color { Color(hex: dark ? 0xFFC575 : 0x91510A) }
    var star: Color { Color(hex: dark ? 0xFFC24B : 0xE08E00) }
    func accent(_ choice: InsightsSettings.Accent?) -> Color {
        switch choice {
        case .ocean: Color(hex: dark ? 0x63D9EE : 0x006F83)
        case .ember: Color(hex: dark ? 0xFFAD77 : 0xB5431A)
        default: Color(hex: dark ? 0xAFACFF : 0x5144CE)
        }
    }
}

struct Paper: ViewModifier {
    @Environment(\.colorScheme) var scheme
    func body(content: Content) -> some View {
        let p = Palette(dark: scheme == .dark)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content.background {
            shape.fill(p.paper)
                .shadow(color: Color(hex: 0x0D173A).opacity(p.dark ? 0.08 : 0.035), radius: 6, y: 3)
        }.overlay { shape.strokeBorder(p.line, lineWidth: 0.8).allowsHitTesting(false) }
    }
}

struct RollValue: ViewModifier {
    @Environment(\.dashboardStill) var reduced
    var text: String
    func body(content: Content) -> some View {
        content.monospacedDigit()
            .contentTransition(reduced ? .identity : .numericText())
            .animation(reduced ? nil : .snappy(duration: 0.32), value: text)
    }
}

struct TraceReveal: ViewModifier {
    @Environment(\.dashboardStill) private var reduced
    @State private var ready = false
    let preview: Bool
    func body(content: Content) -> some View {
        content.mask {
            GeometryReader { size in
                Rectangle().frame(width: size.size.width * (preview || reduced || ready ? 1 : 0))
                    .animation(preview || reduced ? nil : .easeOut(duration: 0.46), value: ready)
            }
        }.onAppear { ready = true }
    }
}

/// Separate styling from Button's native hit target, keyboard behaviour and accessibility.
struct HoverButton: ButtonStyle {
    var radius: CGFloat = 8
    var lift: Bool = false
    @Environment(\.dashboardStill) private var reduced
    @State private var inside = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.10 : inside ? 0.052 : 0),
                        in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .scaleEffect(reduced || !lift ? 1 : configuration.isPressed ? 0.986 : inside ? 1.006 : 1)
            .onHover { inside = $0 }
            .animation(reduced ? nil : .snappy(duration: 0.18), value: inside)
            .animation(reduced ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

struct Switcher<Option: Hashable>: View {
    let choices: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    @Namespace private var tab
    @Environment(\.colorScheme) var scheme
    @Environment(\.dashboardStill) var reduced

    var body: some View {
        let p = Palette(dark: scheme == .dark)
        HStack(spacing: 0) {
            ForEach(choices, id: \.self) { choice in
                let active = selection == choice
                Button { selection = choice } label: {
                    Text(title(choice)).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        .foregroundStyle(active ? p.text : p.muted)
                        .padding(.horizontal, 10).frame(height: 26)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(p.dark ? Color(hex: 0x3B4052) : .white)
                                    .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "selected", in: tab)
                            }
                        }
                }.buttonStyle(HoverButton(radius: 7)).accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(3).background(p.text.opacity(0.063), in: RoundedRectangle(cornerRadius: 10))
            .animation(reduced ? nil : .snappy(duration: 0.27), value: selection)
            .fixedSize()
    }
}

struct RingMark: View {
    var body: some View {
        ZStack {
            ForEach(0..<3) { i in
                let colors: [Color] = [Color(hex: 0x7668FF), Color(hex: 0x399BFF), Color(hex: 0x15C8AE)]
                Circle().trim(from: 0.02, to: [0.87, 0.77, 0.68][i])
                    .stroke(colors[i].gradient, style: StrokeStyle(lineWidth: 3.8, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(2 + 5.5 * CGFloat(i))
            }
        }.frame(width: 34, height: 34).accessibilityHidden(true)
    }
}

extension DashboardView {
    var palette: Palette { Palette(dark: dark) }
    var accent: Color { palette.accent(model.config.insights.accent) }

    func headingLabel(_ label: String) -> some View {
        Text(label.uppercased()).font(.system(size: 10, weight: .semibold))
            .tracking(1.1).foregroundStyle(palette.muted)
    }

    func caption(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.muted)
    }

    func filterMenu<Content: View>(_ title: String, symbol: String, @ViewBuilder _ content: () -> Content) -> some View {
        Menu(content: content) {
            HStack(spacing: 7) {
                Image(systemName: symbol).foregroundStyle(accent)
                Text(title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).frame(height: 30)
                .background(palette.text.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).frame(height: 30).background(palette.text.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            .help(title)
    }

    func segments<T: Hashable>(_ choices: [T], selection: Binding<T>, title: @escaping (T) -> String) -> some View {
        Switcher(choices: choices, selection: selection, title: title)
    }

    func nav(_ page: DashboardPage) -> some View {
        let selected = model.page == page
        return Button { model.open(page) } label: {
            HStack(spacing: 10) {
                Image(systemName: page.symbol).font(.system(size: 15, weight: .medium)).frame(width: 20)
                Text(page.rawValue).font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 0)
                if page == .limits && model.ready {
                    let count = model.quotas.filter(\.risk).count
                    if count > 0 {
                        Text("\(count)").font(.system(size: 11, weight: .bold)).foregroundStyle(overText)
                            .padding(.horizontal, 6).frame(height: 18).background(overText.opacity(0.12), in: Capsule())
                            .accessibilityLabel("\(count) at risk")
                    }
                }
            }.padding(.horizontal, 10).frame(height: 36).foregroundStyle(selected ? accent : palette.muted)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(accent.opacity(dark ? 0.16 : 0.102))
                            .matchedGeometryEffect(id: "activeSection", in: placement)
                    }
                }
        }.buttonStyle(HoverButton(radius: 10)).accessibilityAddTraits(selected ? .isSelected : [])
            .help(DashboardPage.listed.firstIndex(of: page).map { "\(page.rawValue) (⌘\($0 + 1))" } ?? "\(page.rawValue) (⌘,)")
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 9) {
                RingMark()
                Text("RingBar").font(.system(size: 19, weight: .bold, design: .rounded)).tracking(-0.55)
            }.padding(.leading, 7).frame(height: 72)
            headingLabel("Monitor").padding(.leading, 12).padding(.top, 14).padding(.bottom, 5)
            ForEach(DashboardPage.monitor, id: \.self) { nav($0) }
            headingLabel("Usage").padding(.leading, 12).padding(.top, 19).padding(.bottom, 5)
            ForEach(DashboardPage.usage, id: \.self) { nav($0) }
            Spacer(minLength: 4)
            nav(.settings)
            Divider().padding(.horizontal, 6).padding(.vertical, 8)
            HStack(spacing: 7) {
                let sample = model.history is FixtureHistory
                Image(systemName: sample ? "square.stack" : "clock")
                if sample { Text("Sample history") }
                else if let date = model.cards.compactMap({ $0.snapshot?.observedAt }).max() {
                    Text("Latest \(date, style: .time)")
                } else { Text("No readings") }
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(palette.muted)
                .padding(.horizontal, 11).padding(.bottom, 17)
        }.padding(.horizontal, 12).frame(width: 167).frame(maxHeight: .infinity)
            .background(palette.side).overlay(alignment: .trailing) { Rectangle().fill(rule).frame(width: 1) }
            .animation(reduceMotion || expanded ? nil : .snappy(duration: 0.29), value: model.page)
    }

    var toolbar: some View {
        HStack(spacing: 12) {
            if model.page == .burn && (model.selected != nil || model.accountFilter != nil) {
                Button { model.goBack() } label: {
                    Image(systemName: "chevron.left").fontWeight(.semibold).frame(width: 28, height: 28)
                }.buttonStyle(HoverButton()).help("Back (⌘[)").accessibilityLabel("Back")
            }
            Text(model.page == .burn && model.selected != nil ? "Limit detail" : model.page.rawValue)
                .font(.system(size: 25, weight: .bold)).tracking(-0.7).lineLimit(1)
            Spacer(minLength: 0)
            if model.page != .settings {
                segments(ScopeFilter.allCases, selection: $model.scope, title: { $0 == .starred ? "★ Starred" : $0.title })
                    .accessibilityLabel("Profile")
                if model.page == .resets {
                    segments([.month, .quarter, .all], selection: Binding { [.day, .week].contains(model.range) ? .month : model.range } set: { model.range = $0 },
                             title: { $0.rawValue }).accessibilityLabel("Range")
                } else {
                    segments(DashboardRange.allCases, selection: $model.range, title: { $0.rawValue }).accessibilityLabel("Range")
                }
                if model.onRefresh != nil {
                    Button {
                        if !reduceMotion { spin += 360 }
                        model.onRefresh?()
                    } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .semibold))
                            .rotationEffect(.degrees(spin)).frame(width: 30, height: 30)
                            .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: spin)
                    }.buttonStyle(HoverButton()).help("Refresh usage").accessibilityLabel("Refresh usage")
                }
            }
        }.padding(.horizontal, 24).frame(height: 72)
            .overlay(alignment: .bottom) {
                if !expanded && (model.loading || model.refreshing) {
                    RefreshStripe(still: reduceMotion)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.loading || model.refreshing)
    }
}

/// Animate just this strip while a request is in flight. The chart and its current
/// readings stay on screen until the next complete result is ready.
private struct RefreshStripe: View {
    let still: Bool
    @State private var across = false
    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            Capsule().fill(.tint.opacity(0.13))
                .overlay(alignment: .leading) {
                    Capsule().fill(.tint).frame(width: still ? width : width * 0.32)
                        .offset(x: still ? 0 : width * (across ? 0.68 : 0))
                }
                .onAppear {
                    if !still { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { across = true } }
                }
        }.frame(height: 2).padding(.horizontal, 24)
            .accessibilityElement().accessibilityLabel("Refreshing usage")
    }
}

/// Pack by actual title width. A grid of equal cells clips long model names and wastes
/// space on short ones. Both sizing and placement run the same wrapping algorithm.
struct FlowLegend: SwiftUI.Layout {
    let spacing: CGFloat
    private func layout(_ width: CGFloat, _ views: Subviews) -> ([CGPoint], CGSize) {
        var x = 0.0, y = 0.0, h = 0.0, longest = 0.0
        var points = [CGPoint]()
        for view in views {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += h + spacing; h = 0 }
            points.append(.init(x: x,y: y))
            h = max(h,size.height)
            x += min(width, size.width) + spacing
            longest = max(longest, x - spacing)
        }
        return (points, CGSize(width: width.isFinite ? width : longest, height: y + h))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal.width ?? .infinity, subviews).1
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view,point) in zip(subviews,layout(bounds.width, subviews).0) {
            let size = view.sizeThatFits(.unspecified)
            view.place(at: .init(x: bounds.minX + point.x, y: bounds.minY + point.y),
                       proposal: .init(width: min(bounds.width, size.width), height: size.height))
        }
    }
}
