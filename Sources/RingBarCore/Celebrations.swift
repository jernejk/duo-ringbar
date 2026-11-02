import Foundation

public enum CelebrationKind: String, Sendable, Equatable, CaseIterable {
    case weeklyReset, overPace, bankedReset
}

public struct CelebrationEvent: Sendable, Equatable {
    public var kind: CelebrationKind
    public var subscriptionID: String

    public init(kind: CelebrationKind, subscriptionID: String) {
        self.kind = kind
        self.subscriptionID = subscriptionID
    }
}

public struct CelebrationDetector: Sendable {
    struct Memory: Sendable {
        var windowEnd: Date
        var overPaceArmed: Bool
    }

    private var memory: [String: Memory] = [:]
    private var suppressResetUntil: [String: Date] = [:]

    public init() {}

    public mutating func suppressReset(for id: String, until: Date) {
        suppressResetUntil[id] = until
    }

    public mutating func forgetBaselines() { memory = [:] }

    public mutating func events(for states: [SubscriptionState], now: Date) -> [CelebrationEvent] {
        var out: [CelebrationEvent] = []
        for state in states {
            guard state.freshness == .fresh, let window = state.snapshot?.window else { continue }
            let over = state.pace.map { $0.status == .over || $0.status == .farOver } ?? false
            guard var m = memory[state.id] else {
                memory[state.id] = Memory(windowEnd: window.end, overPaceArmed: !over)
                continue
            }
            if window.end.timeIntervalSince(m.windowEnd) >= window.duration / 2 {
                if (suppressResetUntil[state.id] ?? .distantPast) <= now {
                    out.append(CelebrationEvent(kind: .weeklyReset, subscriptionID: state.id))
                }
                m.overPaceArmed = !over
                m.windowEnd = window.end
                memory[state.id] = m
                continue
            }
            if window.end > m.windowEnd { m.windowEnd = window.end }
            if let pace = state.pace {
                if over && m.overPaceArmed {
                    out.append(CelebrationEvent(kind: .overPace, subscriptionID: state.id))
                    m.overPaceArmed = false
                } else if pace.status == .under || (pace.status == .onPace && pace.deltaPoints <= -1) {
                    m.overPaceArmed = true
                }
            }
            memory[state.id] = m
        }
        return out
    }
}

public struct CelebrationGate: Sendable {
    public static let maxPlay: TimeInterval = 30
    private var busyUntil: Date?

    public init() {}

    public mutating func begin(now: Date) -> Bool {
        if let busyUntil, busyUntil > now { return false }
        busyUntil = now.addingTimeInterval(Self.maxPlay)
        return true
    }

    public mutating func end() { busyUntil = nil }
}
