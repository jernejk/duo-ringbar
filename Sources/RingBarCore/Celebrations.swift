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
        var plan: String?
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
            let plan = state.snapshot?.plan?.lowercased()
            let over = state.pace.map { $0.status == .over || $0.status == .farOver } ?? false
            guard var m = memory[state.id] else {
                memory[state.id] = Memory(windowEnd: window.end, overPaceArmed: !over, plan: plan)
                continue
            }
            let changedPlan = m.plan != nil && plan != nil && m.plan != plan
            m.plan = plan
            if changedPlan {
                // A different quota group took over the headline: re-baseline on it, including whether it is already
                // over pace, so its existing state isn't celebrated as a new crossing on the next reading.
                m.windowEnd = window.end
                m.overPaceArmed = !over
                memory[state.id] = m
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
                } else if pace.status == .under || pace.status == .burn || (pace.status == .onPace && pace.deltaPoints <= -1) {
                    m.overPaceArmed = true
                }
            }
            memory[state.id] = m
        }
        return out
    }
}

public struct CelebrationGate: Sendable {
    public enum Admission: Sendable, Equatable {
        case play(Int)
        case replace(Int)
        case skip
    }

    public static let maxPlay: TimeInterval = 30
    private var current: (id: Int, startedAt: TimeInterval)?
    private var lastID = 0

    public init() {}

    public mutating func begin(at time: TimeInterval) -> Admission {
        if let current, time - current.startedAt < Self.maxPlay { return .skip }
        let stuck = current != nil
        lastID += 1
        current = (lastID, time)
        return stuck ? .replace(lastID) : .play(lastID)
    }

    public mutating func end(_ id: Int) {
        if current?.id == id { current = nil }
    }
}
