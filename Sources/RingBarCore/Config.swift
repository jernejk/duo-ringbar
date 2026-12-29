import Foundation

public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    case claude, codex, copilot, antigravity, grok, muse, fixture

    public var defaultSourceIDs: [String] {
        self == .claude ? ["usage-guard"] : sourceIDs.filter { !Self.optInSourceIDs.contains($0) }
    }

    /// Sources that require explicit setup, including vendor CLIs and the Grok Bot usage cache.
    public static let optInSourceIDs: Set<String> = ["app-server", "copilot-api", "grok-billing", "grok-cache", "agy", "claude-cli"]

    public var sourceIDs: [String] {
        switch self {
        case .claude: ["usage-guard", "statusline", "t3-logs", "claude-cli"]
        case .codex: ["rollouts", "usage-guard", "app-server"]
        case .copilot: ["usage-guard", "copilot-api"]
        case .antigravity: ["usage-guard", "agy"]
        case .grok: ["grok-billing", "grok-cache"]
        case .muse: []
        case .fixture: ["fixture"]
        }
    }

    public static let deferredSourceIDs: Set<String> = ["oauth"]
}

public enum Layout: String, Codable, Sendable {
    case combined
    case separate
}

public enum FillAnchor: String, Codable, Sendable, Hashable {
    case outer
    case clockwise
}

/// How a ring with more subscriptions than `maxSegments` picks the ones its icon shows.
public enum IconSelectionMode: String, Codable, Sendable, Hashable {
    /// The ones needing the most attention (`Attention.score`), drawn in position order.
    case attention
    /// The first `maxSegments` by position (the behaviour before attention ranking).
    case position
}

/// Which side of JK's life a ring belongs to; the dashboard groups by it (Personal, Work, or both as Unified).
public enum Scope: String, Codable, Sendable, Hashable, CaseIterable {
    case personal
    case work
}

public struct IconSettings: Codable, Sendable, Equatable {
    public static let segmentRange = 1...4

    public var gapDegrees: Double = 60
    public var fillAnchor: FillAnchor = .outer
    /// The most segments one ring's icon draws; a ring may hold more subscriptions than this.
    public var maxSegments: Int = 4
    public var selection: IconSelectionMode = .attention
    public var style: RingStyle = .segments

    public init(gapDegrees: Double = 60, fillAnchor: FillAnchor = .outer, maxSegments: Int = 4,
                selection: IconSelectionMode = .attention) {
        self.gapDegrees = gapDegrees
        self.fillAnchor = fillAnchor
        self.maxSegments = maxSegments
        self.selection = selection
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gapDegrees = try c.decodeIfPresent(Double.self, forKey: .gapDegrees) ?? 60
        fillAnchor = try c.decodeIfPresent(FillAnchor.self, forKey: .fillAnchor) ?? .outer
        maxSegments = try c.decodeIfPresent(Int.self, forKey: .maxSegments) ?? 4
        selection = try c.decodeIfPresent(IconSelectionMode.self, forKey: .selection) ?? .attention
        style = try c.decodeIfPresent(RingStyle.self, forKey: .style) ?? .segments
    }
}

/// Where usage history and the token ledger are kept (docs/PLAN-attention-dashboard.md §5).
public struct HistorySettings: Codable, Sendable, Equatable {
    public var enabled = true
    /// Default: ~/Library/Application Support/RingBar/history.sqlite.
    public var path: String?

    public init(enabled: Bool = true, path: String? = nil) {
        self.enabled = enabled
        self.path = path
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        path = try c.decodeIfPresent(String.self, forKey: .path)
    }
}

/// A model's API price in USD per million tokens, overriding the built-in table.
public struct ModelPrice: Codable, Sendable, Equatable, Hashable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double?
    public var cacheWrite: Double?

    public init(input: Double, output: Double, cacheRead: Double? = nil, cacheWrite: Double? = nil) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }
}

public struct FixtureSettings: Codable, Sendable, Equatable {
    public var used: Double?
    public var elapsed: Double?
    public var windowDays: Double?
    public var ageMinutes: Double?
    public var unknownReason: String?
    public var plan: String?
    public var unlimited: Bool?
    /// The source name the dropdown shows for this fixture (default "fixture").
    public var source: String?

    public init(used: Double? = nil, elapsed: Double? = nil, windowDays: Double? = nil, ageMinutes: Double? = nil,
                unknownReason: String? = nil, plan: String? = nil, unlimited: Bool? = nil, source: String? = nil) {
        self.used = used
        self.elapsed = elapsed
        self.windowDays = windowDays
        self.ageMinutes = ageMinutes
        self.unknownReason = unknownReason
        self.plan = plan
        self.unlimited = unlimited
        self.source = source
    }
}

public struct CelebrationSettings: Codable, Sendable, Equatable {
    /// The scene that belongs to the lab and to what happened. The other effects look the same for every lab.
    public static let lab = "lab"
    public static let effects: Set<String> = [lab, "confetti", "balloons", "fireworks", "rain", "lasers", "hearts",
                                               "thumbsUp", "thumbsDown", "none"]
    public static let reduceMotionPolicies: Set<String> = ["system", "always", "ignore"]

    public var enabled = true
    public var shortReset = lab
    public var weeklyReset = lab
    public var monthlyReset = lab
    public var bankedReset = lab
    public var surpriseReset = lab
    public var out = lab
    public var overPace = lab
    public var modelLaunch = lab
    public var usageBoost = lab
    public var feature = lab
    public var intensity = 1.0
    public var reduceMotion = "system"
    /// Hold celebrations back while an app fills the screen, so none lands on a presentation.
    public var waitForFullScreen = true

    public subscript(kind: CelebrationKind) -> String {
        get { self[keyPath: Self.path(kind)] }
        set { self[keyPath: Self.path(kind)] = newValue }
    }

    private static func path(_ kind: CelebrationKind) -> WritableKeyPath<CelebrationSettings, String> {
        switch kind {
        case .shortReset: \.shortReset
        case .weeklyReset: \.weeklyReset
        case .monthlyReset: \.monthlyReset
        case .bankedReset: \.bankedReset
        case .surpriseReset: \.surpriseReset
        case .out: \.out
        case .overPace: \.overPace
        case .modelLaunch: \.modelLaunch
        case .usageBoost: \.usageBoost
        case .feature: \.feature
        }
    }

    public func reducesMotion(system: Bool) -> Bool {
        switch reduceMotion {
        case "always": true
        case "ignore": false
        default: system
        }
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CelebrationSettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        shortReset = try c.decodeIfPresent(String.self, forKey: .shortReset) ?? d.shortReset
        weeklyReset = try c.decodeIfPresent(String.self, forKey: .weeklyReset) ?? d.weeklyReset
        monthlyReset = try c.decodeIfPresent(String.self, forKey: .monthlyReset) ?? d.monthlyReset
        bankedReset = try c.decodeIfPresent(String.self, forKey: .bankedReset) ?? d.bankedReset
        surpriseReset = try c.decodeIfPresent(String.self, forKey: .surpriseReset) ?? d.surpriseReset
        out = try c.decodeIfPresent(String.self, forKey: .out) ?? d.out
        overPace = try c.decodeIfPresent(String.self, forKey: .overPace) ?? d.overPace
        modelLaunch = try c.decodeIfPresent(String.self, forKey: .modelLaunch) ?? d.modelLaunch
        usageBoost = try c.decodeIfPresent(String.self, forKey: .usageBoost) ?? d.usageBoost
        feature = try c.decodeIfPresent(String.self, forKey: .feature) ?? d.feature
        waitForFullScreen = try c.decodeIfPresent(Bool.self, forKey: .waitForFullScreen) ?? d.waitForFullScreen
        intensity = try c.decodeIfPresent(Double.self, forKey: .intensity) ?? d.intensity
        reduceMotion = try c.decodeIfPresent(String.self, forKey: .reduceMotion) ?? d.reduceMotion
    }
}

public enum BankedResetMode: String, Codable, Sendable {
    case off, notify, auto
}

public struct BankedResetSettings: Codable, Sendable, Equatable {
    public var mode = BankedResetMode.off
    public var whenRemainingBelow = 0.03
    public var cooldownHours = 24.0
    public var minHoursToReset = 12.0
    public var checkEveryHours = 6.0
    public var codexBinary: String?

    public init(mode: BankedResetMode = .off) { self.mode = mode }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BankedResetSettings()
        mode = try c.decodeIfPresent(BankedResetMode.self, forKey: .mode) ?? d.mode
        whenRemainingBelow = try c.decodeIfPresent(Double.self, forKey: .whenRemainingBelow) ?? d.whenRemainingBelow
        cooldownHours = try c.decodeIfPresent(Double.self, forKey: .cooldownHours) ?? d.cooldownHours
        minHoursToReset = try c.decodeIfPresent(Double.self, forKey: .minHoursToReset) ?? d.minHoursToReset
        checkEveryHours = try c.decodeIfPresent(Double.self, forKey: .checkEveryHours) ?? d.checkEveryHours
        codexBinary = try c.decodeIfPresent(String.self, forKey: .codexBinary)
    }
}

public struct AntigravitySettings: Codable, Sendable, Equatable {
    public var binary: String?

    public init(binary: String? = nil) { self.binary = binary }
}

public struct SubscriptionConfig: Codable, Sendable, Equatable {
    public var id: String
    public var provider: ProviderKind
    public var label: String
    public var color: String
    public var position: Int?
    public var configDir: String?
    public var codexHome: String?
    public var resetFallback: String?
    public var sources: [String]?
    public var t3Instance: String?
    public var fixture: FixtureSettings?
    public var bankedResets: BankedResetSettings?
    public var antigravity: AntigravitySettings?
    /// What the plan costs per month in its billing currency, for the dashboard's value comparison. Optional.
    public var monthlyPrice: Double?
    public var currency: String?
    /// Always show this subscription on the icon, whatever its attention score.
    public var pinned: Bool?

    public init(id: String, provider: ProviderKind, label: String, color: String, position: Int? = nil,
                configDir: String? = nil, codexHome: String? = nil, resetFallback: String? = nil,
                sources: [String]? = nil, t3Instance: String? = nil, fixture: FixtureSettings? = nil,
                bankedResets: BankedResetSettings? = nil, monthlyPrice: Double? = nil, currency: String? = nil, pinned: Bool? = nil,
                antigravity: AntigravitySettings? = nil, copilotOrgPool: Bool? = nil) {
        self.id = id
        self.provider = provider
        self.label = label
        self.color = color
        self.position = position
        self.configDir = configDir
        self.codexHome = codexHome
        self.resetFallback = resetFallback
        self.sources = sources
        self.t3Instance = t3Instance
        self.fixture = fixture
        self.bankedResets = bankedResets
        self.antigravity = antigravity
        self.monthlyPrice = monthlyPrice
        self.currency = currency
        self.pinned = pinned
        self.copilotOrgPool = copilotOrgPool
    }

    /// User-confirmed shared Copilot pool without a separate personal cap. No usage is polled in this mode.
    public var copilotOrgPool: Bool?

    public var isCopilotOrgPool: Bool { provider == .copilot && copilotOrgPool == true }

    public var effectiveSources: [String] { sources ?? provider.defaultSourceIDs }
    public var rgba: RGBA { RGBA(hex: color) ?? RGBA(0.5, 0.5, 0.5) }
}

public struct RingConfig: Codable, Sendable, Equatable {
    public static let subscriptionRange = 1...12

    public var id: String
    public var label: String?
    public var enabled: Bool
    public var scope: Scope
    public var subscriptions: [SubscriptionConfig]

    public init(id: String, label: String? = nil, enabled: Bool = true, scope: Scope = .personal,
                subscriptions: [SubscriptionConfig]) {
        self.id = id
        self.label = label
        self.enabled = enabled
        self.scope = scope
        self.subscriptions = subscriptions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        scope = try c.decodeIfPresent(Scope.self, forKey: .scope) ?? .personal
        subscriptions = try c.decode([SubscriptionConfig].self, forKey: .subscriptions)
        // Upgrade only exact legacy plan labels in memory. Keep IDs and user-defined labels intact.
        for i in subscriptions.indices {
            let sub = subscriptions[i]
            switch (sub.provider, sub.label) {
            case (.claude, "Claude Max 20x"), (.claude, "Claude 20x"): subscriptions[i].label = "Claude Ultra"
            case (.claude, "Claude Max 5x"): subscriptions[i].label = "Claude Max"
            case (.codex, "Codex $100"): subscriptions[i].label = "Codex · ChatGPT Pro 100"
            case (.codex, "Codex $200"): subscriptions[i].label = "Codex · ChatGPT Pro 200"
            case (.codex, "Codex $500"): subscriptions[i].label = "Codex · ChatGPT Pro 500"
            default: break
            }
        }
    }

    public var displayLabel: String { label ?? id.capitalized }

    public var orderedSubscriptions: [SubscriptionConfig] {
        subscriptions.enumerated()
            .sorted { ($0.element.position ?? $0.offset, $0.offset) < ($1.element.position ?? $1.offset, $1.offset) }
            .map(\.element)
    }
}

public struct RingBarConfig: Codable, Sendable, Equatable {
    public var version: Int
    public var rings: [RingConfig]
    public var pace: PaceSettings
    public var refreshSeconds: Double
    public var staleAfterMinutes: Double
    public var maxAgeMinutes: Double
    public var monochrome: Bool
    public var layout: Layout
    public var icon: IconSettings
    public var celebrations: CelebrationSettings
    public var history: HistorySettings
    public var insights = InsightsSettings()
    public var reports: [UsageReport] = []
    /// Per-model API prices (USD per million tokens) that override the built-in table.
    public var pricing: [String: ModelPrice]

    public init(version: Int = 1, rings: [RingConfig], pace: PaceSettings = PaceSettings(), refreshSeconds: Double = 300,
                staleAfterMinutes: Double = 30, maxAgeMinutes: Double = 720, monochrome: Bool = false,
                layout: Layout = .combined, icon: IconSettings = IconSettings(),
                celebrations: CelebrationSettings = CelebrationSettings(), history: HistorySettings = HistorySettings(),
                pricing: [String: ModelPrice] = [:]) {
        self.version = version
        self.rings = rings
        self.pace = pace
        self.refreshSeconds = refreshSeconds
        self.staleAfterMinutes = staleAfterMinutes
        self.maxAgeMinutes = maxAgeMinutes
        self.monochrome = monochrome
        self.layout = layout
        self.icon = icon
        self.celebrations = celebrations
        self.history = history
        self.pricing = pricing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        insights = try c.decodeIfPresent(InsightsSettings.self, forKey: .insights) ?? InsightsSettings()
        reports = try c.decodeIfPresent([UsageReport].self, forKey: .reports) ?? []
        rings = try c.decode([RingConfig].self, forKey: .rings)
        pace = try c.decodeIfPresent(PaceSettings.self, forKey: .pace) ?? PaceSettings()
        refreshSeconds = try c.decodeIfPresent(Double.self, forKey: .refreshSeconds) ?? 300
        staleAfterMinutes = try c.decodeIfPresent(Double.self, forKey: .staleAfterMinutes) ?? 30
        maxAgeMinutes = try c.decodeIfPresent(Double.self, forKey: .maxAgeMinutes) ?? 720
        monochrome = try c.decodeIfPresent(Bool.self, forKey: .monochrome) ?? false
        layout = try c.decodeIfPresent(Layout.self, forKey: .layout) ?? .combined
        icon = try c.decodeIfPresent(IconSettings.self, forKey: .icon) ?? IconSettings()
        celebrations = try c.decodeIfPresent(CelebrationSettings.self, forKey: .celebrations) ?? CelebrationSettings()
        history = try c.decodeIfPresent(HistorySettings.self, forKey: .history) ?? HistorySettings()
        pricing = try c.decodeIfPresent([String: ModelPrice].self, forKey: .pricing) ?? [:]
    }

    public var enabledRings: [RingConfig] { rings.filter(\.enabled) }

    public static let defaultJSON = """
    {
      "version": 1,
      "rings": [
        { "id": "personal", "label": "Personal", "enabled": true, "subscriptions": [
          { "id": "claude-personal", "provider": "claude", "label": "Claude Ultra", "color": "#D97757",
            "position": 0, "configDir": "~/.claude", "resetFallback": "SUN 10:00 Australia/Brisbane",
            "sources": ["usage-guard"] },
          { "id": "codex-personal", "provider": "codex", "label": "Codex · ChatGPT Pro 100", "color": "#10A37F",
            "position": 1, "codexHome": "~/.codex", "sources": ["rollouts", "usage-guard"],
            "bankedResets": { "mode": "off", "whenRemainingBelow": 0.03, "cooldownHours": 24, "minHoursToReset": 12 } }
        ]}
      ],
      "pace": { "graceFraction": 0.03, "onPaceFrom": 0.9, "yellowAt": 1.0, "orangeAt": 1.15, "redAt": 1.3333 },
      "refreshSeconds": 300,
      "staleAfterMinutes": 30,
      "maxAgeMinutes": 720,
      "monochrome": false,
      "layout": "combined",
      "icon": { "gapDegrees": 60, "fillAnchor": "outer" },
      "celebrations": { "enabled": true }
    }

    """

    public static var builtInDefault: RingBarConfig {
        try! JSONDecoder().decode(RingBarConfig.self, from: Data(defaultJSON.utf8))
    }
}

public struct ConfigIssue: Sendable, Equatable, CustomStringConvertible {
    public var message: String
    public var isError: Bool

    public static func error(_ m: String) -> ConfigIssue { ConfigIssue(message: m, isError: true) }
    public static func warning(_ m: String) -> ConfigIssue { ConfigIssue(message: m, isError: false) }
    public var description: String { (isError ? "error: " : "warning: ") + message }
}

public enum ConfigValidator {
    public static func validate(_ config: RingBarConfig, home: URL) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        issues += config.insightIssues()
        let enabled = config.enabledRings
        if enabled.isEmpty { issues.append(.error("at least one ring must be enabled")) }

        var ringIDs = Set<String>(), subIDs = Set<String>()
        for ring in config.rings {
            if !ringIDs.insert(ring.id).inserted { issues.append(.error("duplicate ring id \"\(ring.id)\"")) }
            if ring.enabled && !RingConfig.subscriptionRange.contains(ring.subscriptions.count) {
                let range = RingConfig.subscriptionRange
                issues.append(.error("ring \"\(ring.id)\" has \(ring.subscriptions.count) subscriptions; each ring holds \(range.lowerBound)–\(range.upperBound)"))
            }
            let positions = ring.subscriptions.compactMap(\.position)
            if Set(positions).count != positions.count {
                issues.append(.error("ring \"\(ring.id)\" has duplicate subscription positions"))
            }
            for sub in ring.subscriptions {
                if !subIDs.insert(sub.id).inserted { issues.append(.error("duplicate subscription id \"\(sub.id)\"")) }
                issues += validate(sub, home: home)
            }
        }

        var bankedAccounts: [String: String] = [:]
        for sub in enabled.flatMap(\.subscriptions) where sub.provider == .codex && (sub.bankedResets?.mode ?? .off) != .off {
            guard case .success(let account) = PathGuard.validate(sub.codexHome ?? "~/.codex", as: .codex, home: home) else { continue }
            if let other = bankedAccounts[account.path] {
                issues.append(.error("subscriptions \"\(other)\" and \"\(sub.id)\" both use banked resets for the same Codex account; turn it off on one"))
            } else {
                bankedAccounts[account.path] = sub.id
            }
        }

        let p = config.pace
        let numbers = [p.graceFraction, p.onPaceFrom, p.yellowAt, p.orangeAt, p.redAt, p.burnFrom, p.burnStrongAt,
                       config.refreshSeconds, config.staleAfterMinutes, config.maxAgeMinutes, config.icon.gapDegrees]
        if numbers.contains(where: { !$0.isFinite }) { issues.append(.error("all numbers must be finite")) }
        if !(0...0.5).contains(p.graceFraction) { issues.append(.error("pace.graceFraction must be 0–0.5")) }
        if !(p.onPaceFrom > 0 && p.onPaceFrom <= p.yellowAt && p.yellowAt < p.orangeAt && p.orangeAt < p.redAt && p.redAt <= 10) {
            issues.append(.error("pace thresholds must satisfy 0 < onPaceFrom ≤ yellowAt < orangeAt < redAt ≤ 10"))
        }
        if !(p.burnFrom > 1 && p.burnFrom < p.burnStrongAt && p.burnStrongAt <= 20) {
            issues.append(.error("pace burn thresholds must satisfy 1 < burnFrom < burnStrongAt ≤ 20"))
        }
        if !IconSettings.segmentRange.contains(config.icon.maxSegments) {
            issues.append(.error("icon.maxSegments must be \(IconSettings.segmentRange.lowerBound)–\(IconSettings.segmentRange.upperBound)"))
        }
        if let path = config.history.path {
            let expanded = PathGuard.expand(path, home: home)
            if !expanded.hasPrefix("/") {
                issues.append(.error("history.path must be an absolute path"))
            } else if PathGuard.hasForbiddenComponent(path) || PathGuard.touchesClientAccount(URL(fileURLWithPath: expanded)) {
                issues.append(.error("history.path \(path) is inside a client account folder and is never used"))
            }
        }
        for (model, price) in config.pricing.sorted(by: { $0.key < $1.key }) {
            let values = [price.input, price.output, price.cacheRead ?? 0, price.cacheWrite ?? 0]
            if values.contains(where: { !$0.isFinite || $0 < 0 }) {
                issues.append(.error("pricing.\(model): prices must be finite and non-negative (USD per million tokens)"))
            }
        }
        if !(60...3_600).contains(config.refreshSeconds) { issues.append(.error("refreshSeconds must be 60–3600")) }
        if !(config.staleAfterMinutes >= 1 && config.staleAfterMinutes < config.maxAgeMinutes && config.maxAgeMinutes <= 10_080) {
            issues.append(.error("freshness must satisfy 1 ≤ staleAfterMinutes < maxAgeMinutes ≤ 10080"))
        }
        if !(20...120).contains(config.icon.gapDegrees) { issues.append(.error("icon.gapDegrees must be 20–120")) }
        if config.version != 1 { issues.append(.warning("unknown config version \(config.version); reading it as version 1")) }
        let c = config.celebrations
        for kind in CelebrationKind.allCases where !CelebrationSettings.effects.contains(c[kind]) {
            issues.append(.error("celebrations.\(kind.rawValue) \"\(c[kind])\" must be one of \(CelebrationSettings.effects.sorted().joined(separator: ", "))"))
        }
        if !(c.intensity.isFinite && (0.25...2).contains(c.intensity)) { issues.append(.error("celebrations.intensity must be 0.25–2")) }
        if !CelebrationSettings.reduceMotionPolicies.contains(c.reduceMotion) {
            issues.append(.error("celebrations.reduceMotion must be system, always or ignore"))
        }
        return issues
    }

    static func validate(_ sub: SubscriptionConfig, home: URL) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        let name = "subscription \"\(sub.id)\""
        if RGBA(hex: sub.color) == nil { issues.append(.error("\(name): color must be #RRGGBB or #RRGGBBAA")) }
        if sub.label.trimmingCharacters(in: .whitespaces).isEmpty { issues.append(.error("\(name): label is empty")) }

        // A source this build can't use is skipped, not fatal: a config written for another build keeps its rings.
        let valid = sub.provider.sourceIDs
        for source in sub.effectiveSources where !valid.contains(source) {
            if ProviderKind.deferredSourceIDs.contains(source) {
                issues.append(.warning("\(name): source \"\(source)\" is not available in this build (see docs/DESIGN.md §4.2), so it is skipped"))
            } else {
                issues.append(.warning("\(name): source \"\(source)\" is not valid for provider \(sub.provider.rawValue), so it is skipped"))
            }
        }
        if sub.copilotOrgPool == true, sub.provider != .copilot {
            issues.append(.error("\(name): copilotOrgPool is only valid for GitHub Copilot"))
        }
        if !sub.isCopilotOrgPool, !valid.isEmpty, !sub.effectiveSources.contains(where: valid.contains) {
            issues.append(.warning("\(name): no usable sources, so it always shows grey (valid: \(valid.joined(separator: ", ")))"))
        }

        let pathFields: [(String, String?, PathGuard.Root)] = [
            ("configDir", sub.configDir, .claude), ("codexHome", sub.codexHome, .codex),
        ]
        for (field, value, root) in pathFields {
            guard let value else { continue }
            if PathGuard.hasForbiddenComponent(value) {
                issues.append(.error("\(name): \(field) \(value) belongs to a client account and is never used"))
                continue
            }
            if case .failure(let e) = PathGuard.validate(value, as: root, home: home) {
                issues.append(.error("\(name): \(field): \(e)"))
            }
        }
        if sub.configDir != nil && sub.provider != .claude {
            issues.append(.warning("\(name): configDir is only used by the claude provider"))
        }
        if sub.codexHome != nil && sub.provider != .codex {
            issues.append(.warning("\(name): codexHome is only used by the codex provider"))
        }
        if let fallback = sub.resetFallback, RecurringReset.parse(fallback) == nil {
            issues.append(.error("\(name): resetFallback \"\(fallback)\" must look like \"SUN 10:00 Australia/Brisbane\" or \"MONTH 1 00:00 UTC\""))
        }
        if let instance = sub.t3Instance,
           instance.isEmpty || !instance.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) {
            issues.append(.error("\(name): t3Instance must match [A-Za-z0-9_-]+"))
        }
        if let instance = sub.t3Instance, !T3LogSource.isPersonalInstance(instance) {
            issues.append(.error("\(name): t3Instance belongs to a client account"))
        }
        if let settings = sub.antigravity {
            if sub.provider != .antigravity {
                issues.append(.warning("\(name): antigravity settings are only used by the antigravity provider"))
            }
            if let binary = settings.binary {
                let expanded = PathGuard.expand(binary, home: home)
                if !expanded.hasPrefix("/") || expanded.utf8.contains(0) {
                    issues.append(.error("\(name): antigravity.binary must be an absolute path"))
                } else if PathGuard.touchesClientAccount(URL(fileURLWithPath: expanded)) {
                    issues.append(.error("\(name): antigravity.binary is inside a client account folder and is never used"))
                }
            }
        }
        if let b = sub.bankedResets {
            if sub.provider != .codex && b.mode != .off {
                issues.append(.error("\(name): bankedResets are only supported for the codex provider"))
            }
            let values = [b.whenRemainingBelow, b.cooldownHours, b.minHoursToReset, b.checkEveryHours]
            if values.contains(where: { !$0.isFinite }) { issues.append(.error("\(name): bankedResets values must be finite")) }
            if !(0...0.5).contains(b.whenRemainingBelow) { issues.append(.error("\(name): bankedResets.whenRemainingBelow must be 0–0.5")) }
            if !(1...720).contains(b.cooldownHours) { issues.append(.error("\(name): bankedResets.cooldownHours must be 1–720")) }
            if !(0...168).contains(b.minHoursToReset) { issues.append(.error("\(name): bankedResets.minHoursToReset must be 0–168")) }
            if !(1...48).contains(b.checkEveryHours) { issues.append(.error("\(name): bankedResets.checkEveryHours must be 1–48")) }
            if let binary = b.codexBinary {
                let expanded = PathGuard.expand(binary, home: home)
                if !expanded.hasPrefix("/") {
                    issues.append(.error("\(name): bankedResets.codexBinary must be an absolute path"))
                } else if PathGuard.touchesClientAccount(URL(fileURLWithPath: expanded)) {
                    issues.append(.error("\(name): bankedResets.codexBinary \(binary) is inside a client account folder and is never used"))
                }
            }
        }
        if let code = sub.currency, !ExchangeRates.codes.contains(code) {
            issues.append(.error("\(name): unsupported billing currency"))
        }
        if let price = sub.monthlyPrice, !(price.isFinite && price >= 0) {
            issues.append(.error("\(name): monthlyPrice must be a non-negative number"))
        }
        if let f = sub.fixture {
            let values = [f.used, f.elapsed, f.windowDays, f.ageMinutes].compactMap { $0 }
            if values.contains(where: { !$0.isFinite || $0 < 0 }) {
                issues.append(.error("\(name): fixture values must be finite and non-negative"))
            }
        }
        return issues
    }
}
