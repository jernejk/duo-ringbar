import SwiftUI
import RingBarCore

struct DashboardSettings: View {
    @Bindable var model: DashboardModel
    @State var draft: RingBarConfig
    @State private var message: String?
    var fx: DisplayMoney { DisplayMoney(draft.insights, rates: model.rateStore.rates) }
    @State private var addingReport = false
    @State private var previews: [CelebrationKind: Int] = [:]
    @Environment(\.colorScheme) private var scheme

    func setting<T>(_ key: WritableKeyPath<InsightsSettings, T?>, _ fallback: T) -> Binding<T> {
        Binding(get: { draft.insights[keyPath: key] ?? fallback }, set: { draft.insights[keyPath: key] = $0 })
    }
    var tray: ScopeFilter { draft.insights.tray ?? .starred }
    var targets: [SubscriptionConfig] { draft.visibleRings(tray).flatMap(\.orderedSubscriptions) }
    var focus: Binding<String> {
        Binding(get: {
            let id = draft.insights.focus?[tray.rawValue] ?? ""
            return targets.contains { $0.id == id } ? id : ""
        }, set: { id in
            var values = draft.insights.focus ?? [:]
            values[tray.rawValue] = id
            draft.insights.focus = values
        })
    }
    func section<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(title, systemImage: icon).font(.system(size: 15, weight: .semibold))
            Divider()
            content()
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(Paper())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Menu bar, profiles and alerts").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if let message { Text(message).foregroundStyle(.orange).font(.callout) }
                if model.history is FixtureHistory { Text("Preview only").foregroundStyle(.secondary) }
                Button("Revert") { draft = model.config; message = nil }.disabled(draft == model.config)
                Button("Save changes") {
                    if let save = model.onSave { message = save(draft) }
                }.buttonStyle(.borderedProminent).disabled(model.onSave == nil || model.history is FixtureHistory || draft == model.config)
            }
            HStack(alignment: .top, spacing: 15) {
                VStack(spacing: 14) {
                    section("Menu bar", icon: "circle.circle") {
                        Picker("Profile", selection: setting(\.tray, .starred)) {
                            ForEach(ScopeFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented)
                        Picker("Menu rows", selection: setting(\.detailedMenu, false)) {
                            Text("At a glance").tag(false)
                            Text("Every detail").tag(true)
                        }.pickerStyle(.segmented)
                        Text("Hold ⌥ while opening the menu to see the other one.").font(.caption).foregroundStyle(.secondary)
                        Picker("Display", selection: $draft.icon.style) {
                            ForEach(RingStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        if [.segments, .nested, .individual].contains(draft.icon.style) {
                            Picker("Maximum shown", selection: $draft.icon.maxSegments) {
                                ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
                            }.pickerStyle(.segmented)
                            Picker("Choose by", selection: $draft.icon.selection) {
                                Text("Attention").tag(IconSelectionMode.attention)
                                Text("Position").tag(IconSelectionMode.position)
                            }
                        } else if draft.icon.style == .focus {
                            Picker("Subscription", selection: focus) {
                                Text("Automatic").tag("")
                                ForEach(targets, id: \.id) { Text($0.label).tag($0.id) }
                            }
                        } else if draft.icon.style == .highestPrice {
                            Text("Uses the highest monthly price in this profile. With no prices, the most pressing plan wins.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Toggle("Monochrome icon", isOn: $draft.monochrome)
                            Spacer()
                            if !targets.isEmpty { iconPreview }
                        }
                        if targets.isEmpty { Text("No subscriptions assigned. The menu will still open.").foregroundStyle(.orange) }
                        if let opens = model.opensAtLogin {
                            Toggle("Open RingBar at login", isOn: Binding(get: { opens }, set: { model.openAtLogin($0) }))
                            if let problem = model.loginProblem { Text(problem).foregroundStyle(.orange).font(.callout) }
                            Text("Nothing is recorded while it isn't running. This takes effect at once.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    section("Dashboard", icon: "rectangle.3.group") {
                        Picker("Start on", selection: setting(\.dashboard, .starred)) {
                            ForEach(ScopeFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented)
                        Picker("Appearance", selection: setting(\.theme, .system)) {
                            ForEach(InsightsSettings.Theme.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                        }
                        Picker("Accent", selection: setting(\.accent, .system)) {
                            ForEach(InsightsSettings.Accent.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                        }
                        Stepper("Poll every \(Int(draft.refreshSeconds / 60)) min", value: $draft.refreshSeconds, in: 60...3600, step: 60)
                        Text("History is \(draft.history.enabled ? "on" : "off"). Cloud usage syncs at most every 30 minutes.")
                            .font(.caption).foregroundStyle(.secondary)
                        Toggle("Look up reset announcements", isOn: setting(\.resetNews, true))
                        Text("Checks tokenusage.dev, codex-reset.com and codex-resets.com for announcements. Forecasts never change your readings.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Toggle("Model launches and limited offers", isOn: setting(\.labNews, true))
                            .disabled(draft.insights.resetNews == false)
                        Text("Checks OpenAI and Claude release notes every six hours. First sync is quiet. No account or usage details are sent.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    section("Motion and effects", icon: "sparkles") {
                        Picker("Motion", selection: $draft.celebrations.reduceMotion) {
                            Text("Follow macOS").tag("system")
                            Text("Always reduce").tag("always")
                            Text("Full motion").tag("ignore")
                        }
                        Toggle("Celebrations", isOn: $draft.celebrations.enabled)
                        if draft.celebrations.enabled {
                            ForEach(CelebrationKind.allCases, id: \.self) { effect($0) }
                            Toggle("Wait while an app is full screen", isOn: $draft.celebrations.waitForFullScreen)
                            HStack {
                                Text("Intensity")
                                Slider(value: $draft.celebrations.intensity, in: 0.25...2, step: 0.05)
                                    .accessibilityLabel("Effect intensity")
                                Text(draft.celebrations.intensity, format: .percent).monospacedDigit().frame(width: 45)
                            }
                        }
                        Text("“Made for the lab” shows whose limit it was and what happened to it. Reduced motion shows a still card, and keeps charts, numbers and menu rings still.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(spacing: 14) {
                    section("Subscriptions", icon: "person.2") {
                        HStack {
                            Text("Main currency")
                            CurrencyPicker(code: setting(\.currency, "AUD"), main: draft.insights.mainCurrency, title: "Main currency")
                            Spacer()
                            Button(model.rateStore.fetching ? "Updating…" : "Refresh rates") {
                                Task { await model.rateStore.sync(force: true) }
                            }.disabled(model.rateStore.fetching || model.history is FixtureHistory)
                        }
                        if let rates = fx.rates {
                            Text("RBA · " + rates.date + " · US$1 ≈ " + fx.money(1, precise: true))
                                .font(.caption).foregroundStyle(.secondary)
                        } else if fx.fallback {
                            marked("* USD until the first RBA sync").font(.caption)
                        }
                        if model.rateStore.failed {
                            Text("Rate update failed. Retrying automatically.").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("Enter each monthly bill in its original currency. Changing the code keeps the number you entered.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        ForEach(draft.rings.indices, id: \.self) { r in
                            if draft.rings[r].enabled {
                                ForEach(draft.rings[r].subscriptions.indices, id: \.self) { i in
                                    subscription(r, i)
                                }
                            }
                        }
                        Divider()
                        let bills = draft.enabledRings.flatMap(\.subscriptions).filter { $0.monthlyPrice != nil }
                        let monthly = bills.compactMap { $0.monthlyUSD(fx.rates) }
                        HStack {
                            Text("All profiles · monthly")
                            Spacer()
                            marked(monthly.count == bills.count ? fx.money(monthly.reduce(0, +), precise: true) : "Awaiting rates").monospacedDigit().bold()
                        }
                    }
                    section("Cloud reports", icon: "cloud") {
                        ForEach($draft.reports) { $report in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Toggle(report.label, isOn: Binding(get: { report.enabled != false }, set: { report.enabled = $0 }))
                                    Spacer()
                                    scopePicker($report.scope)
                                }
                                if let message = model.coverage.reports[report.id]?.message {
                                    Text(message).foregroundStyle(.orange).font(.caption)
                                }
                            }
                        }
                        Button("Add usage report…") { addingReport = true }
                            .sheet(isPresented: $addingReport) {
                                AddReport { report in
                                    draft.reports.append(report)
                                    addingReport = false
                                }
                            }
                        Text("Foundry uses Azure CLI. OpenAI and Claude require organization admin access. Enable a single organization report or separate reports by key ID.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    section("Alerts", icon: "bell") {
                        HStack {
                            Button("Use 75% and 90%") { draft.insights.warning = 75; draft.insights.critical = 90 }
                            Button("Turn off") {
                                draft.insights.warning = 0
                                draft.insights.critical = 0
                                draft.insights.overPace = false
                                draft.insights.earlyReset = false
                                draft.insights.manualResetExpiry = false
                            }
                        }
                        threshold("Warning", setting(\.warning, 0))
                        threshold("Critical", setting(\.critical, 0))
                        Toggle("Notify when far over pace", isOn: setting(\.overPace, false))
                        Toggle("Notify when limits are reset early", isOn: setting(\.earlyReset, true))
                        Text("Once per threshold per confirmed period. Set to zero to disable.").font(.caption).foregroundStyle(.secondary)
                        Divider()
                        Toggle("Manual reset expiring soon", isOn: setting(\.manualResetExpiry, false))
                        Text("Remind me once during the final 24 hours of a manual reset, for every subscription that reports an expiry. This never spends one.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.padding(.horizontal, 24).padding(.bottom, 24)
    }

    func effect(_ kind: CelebrationKind) -> some View {
        HStack {
            Picker(kind.title, selection: $draft.celebrations[kind]) {
                Text("Made for the lab").tag(CelebrationSettings.lab)
                Divider()
                ForEach(CelebrationSettings.effects.subtracting([CelebrationSettings.lab, "none"]).sorted(), id: \.self) { effect in
                    Text(effect.replacingOccurrences(of: "thumbs", with: "thumbs ").capitalized).tag(effect)
                }
                Divider()
                Text("None").tag("none")
            }
            if let preview = model.onPreview {
                // The next press shows the next lab that has a scene for this.
                Button {
                    let samples = CelebrationEvent.samples(now: Date()).filter { $0.kind == kind }
                    guard !samples.isEmpty else { return }
                    preview(samples[previews[kind, default: 0] % samples.count], draft.celebrations[kind])
                    previews[kind, default: 0] += 1
                } label: { Image(systemName: "play.fill") }
                    .buttonStyle(.borderless).disabled(draft.celebrations[kind] == "none")
                    .help("Play it. Press again for the next lab.").accessibilityLabel("Preview \(kind.title)")
            }
        }
    }

    @ViewBuilder var iconPreview: some View {
        let rings = draft.trayRings.map {
            Attention.iconSelection(for: $0, states: model.states, config: draft, now: model.now, rates: fx.rates)
        }
        let drawing = RingRenderModel(states: rings, appearance: scheme == .dark ? .dark : .light,
                                      monochrome: draft.monochrome, icon: draft.icon)
        if let image = RingRenderer.render(drawing, scale: 4) {
            Image(decorative: image, scale: 2).renderingMode(draft.monochrome ? .template : .original)
                .resizable().scaledToFit().frame(maxWidth: 140, maxHeight: 36, alignment: .trailing)
                .help(rings.flatMap { $0 }.map(\.label).joined(separator: " · "))
        }
    }

    func scopePicker(_ selection: Binding<Scope>) -> some View {
        Picker("Profile", selection: selection) {
            Text("Personal").tag(Scope.personal)
            Text("Work").tag(Scope.work)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 136)
    }
    func threshold(_ title: String, _ percent: Binding<Int>) -> some View {
        Stepper(value: percent, in: 0...100, step: 5) {
            Text(title + "  " + (percent.wrappedValue == 0 ? "Off" : "\(percent.wrappedValue)%"))
        }
    }
    func subscription(_ r: Int, _ i: Int) -> some View {
        let sub = draft.rings[r].subscriptions[i]
        let scope = Binding<Scope>(get: { draft.scope(of: sub, in: draft.rings[r]) }, set: { value in
            var mapping = draft.insights.scopes ?? [:]
            mapping[sub.id] = value
            draft.insights.scopes = mapping
        })
        let code = sub.currency ?? (sub.monthlyPrice == nil ? draft.insights.mainCurrency : "USD")
        let price = Binding<Double?>(get: { draft.rings[r].subscriptions[i].monthlyPrice }, set: { amount in
            draft.rings[r].subscriptions[i].monthlyPrice = amount
            if amount != nil, draft.rings[r].subscriptions[i].currency == nil {
                draft.rings[r].subscriptions[i].currency = code
            }
        })
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Circle().fill(Color(sub.rgba)).frame(width: 8, height: 8)
                Text(sub.label).lineLimit(2).help(sub.label)
                Spacer()
                scopePicker(scope)
            }
            if sub.provider == .copilot {
                Toggle("Organization pool (no personal cap)", isOn: Binding(
                    get: { draft.rings[r].subscriptions[i].isCopilotOrgPool },
                    set: { draft.rings[r].subscriptions[i].copilotOrgPool = $0 ? true : nil }
                )).help("Enable only after checking GitHub. Turn off if a personal Copilot budget applies.")
                    .padding(.leading, 16)
                Link("GitHub’s guide to checking AI usage", destination: URL(string: "https://docs.github.com/en/copilot/how-tos/manage-and-track-spending/monitor-ai-usage")!)
                    .padding(.leading, 16)
            }
            HStack(spacing: 6) {
                TextField("Price", value: price, format: .number)
                    .accessibilityLabel(sub.label + " monthly price")
                    .multilineTextAlignment(.trailing).frame(width: 86)
                CurrencyPicker(code: Binding(get: { code }, set: { draft.rings[r].subscriptions[i].currency = $0 }),
                               main: draft.insights.mainCurrency, title: sub.label + " billing currency")
                Spacer()
                if let usd = sub.monthlyUSD(fx.rates), code != draft.insights.mainCurrency {
                    marked((fx.fallback ? "" : "≈ ") + fx.money(usd, precise: true)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
            }.padding(.leading, 16)
        }
    }
}

private struct AddReport: View {
    var add: (UsageReport) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: UsageReport.Kind = .foundry
    @State private var name = ""
    @State private var scope: Scope = .personal
    @State private var resource = ""
    @State private var keyID = ""
    @State private var id = UUID().uuidString.lowercased()

    private var report: UsageReport {
        UsageReport(id: kind.rawValue + "-" + id, label: name, provider: kind, scope: scope,
                    resource: kind == .foundry ? resource : nil,
                    keyID: kind != .foundry && !keyID.isEmpty ? keyID : nil)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Add a usage report").font(.title2.weight(.semibold))
            Picker("Provider", selection: $kind) {
                Text("Azure Foundry").tag(UsageReport.Kind.foundry)
                Text("OpenAI").tag(UsageReport.Kind.openai)
                Text("Claude").tag(UsageReport.Kind.anthropic)
            }.pickerStyle(.segmented)
            TextField("Display name", text: $name)
            Picker("Profile", selection: $scope) {
                Text("Personal").tag(Scope.personal)
                Text("Work").tag(Scope.work)
            }.pickerStyle(.segmented)
            if kind == .foundry {
                TextField("Azure resource ID", text: $resource)
                Text("Use the full Microsoft.CognitiveServices account resource ID. Azure CLI needs read access to its metrics.")
                    .foregroundStyle(.secondary)
            } else {
                TextField("Public API key ID (optional)", text: $keyID)
                Text("Never enter a secret. Leave the ID empty for the whole organization. RingBar reads the admin credential from " +
                    (kind == .openai ? "OPENAI_ADMIN_KEY." : "ANTHROPIC_ADMIN_KEY.")).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add report") { add(report) }.disabled(!report.valid).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 460)
    }
}
