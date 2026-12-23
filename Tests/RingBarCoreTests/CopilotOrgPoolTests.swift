import Foundation
import Testing
@testable import RingBarCore

struct CopilotOrgPoolTests {
    @Test func onlyAnExplicitCopilotSettingSelectsOrgPool() throws {
        var sub = T.sub("copilot", provider: .copilot)
        let now = Date()
        let unknown = StateBuilder.build(sub, snapshot: nil, config: T.config([sub]), now: now)
        #expect(!unknown.isCopilotOrgPool)
        #expect(RowPresenter.present(unknown, now: now, formatter: DisplayFormatter()).trailing == "—")

        sub.copilotOrgPool = true
        let decoded = try JSONDecoder().decode(SubscriptionConfig.self, from: JSONEncoder().encode(sub))
        #expect(decoded.isCopilotOrgPool)
        sub.provider = .codex
        #expect(!sub.isCopilotOrgPool)
    }

    @Test func pooledModeSuppressesPreviousCappedDataAcrossPresenters() {
        var sub = T.sub("copilot", provider: .copilot)
        sub.copilotOrgPool = true
        let now = Date()
        let prior = UsageSnapshot(reading: SourceReading(
            usedFraction: 1, window: .fixed(end: now.addingTimeInterval(600), length: 3600),
            observedAt: now, source: "synthetic"), fetchedAt: now)
        let config = T.config([sub])
        let state = StateBuilder.build(sub, snapshot: prior, lastError: "previous error", config: config, now: now)
        #expect(state.isCopilotOrgPool)
        #expect(!state.isUnlimited)
        #expect(state.snapshot == nil && state.used == nil && state.remaining == nil && state.pace == nil)
        #expect(state.diagnosis == nil && state.lastError == nil)
        #expect(RowPresenter.present(state, now: now, formatter: DisplayFormatter()).trailing == "Org pool")
        #expect(RowPresenter.glance(state, config: config, now: now, formatter: DisplayFormatter()).trailing == "Org pool")
        #expect(StatusSummary.lines([state]).first?.contains("no personal cap shown") == true)
        let quota = QuotaInsight(state, config: config, now: now)
        #expect(quota.status == "Org pool" && !quota.confirmed && !quota.risk)
    }

    @Test func settingPersistsAndCreatesANonPollingProvider() async throws {
        let home = try TempHome()
        let json = """
        {"version":1,"rings":[{"id":"work","subscriptions":[
          {"id":"copilot","provider":"copilot","label":"Copilot","color":"#8957E5","sources":["copilot-api"]}
        ]}]}
        """
        let url = try home.write("config.json", json)
        let store = ConfigStore(url: url, home: home.url)
        let first = store.load(createIfMissing: false, lastGood: nil)
        var edited = first.config
        edited.rings[0].subscriptions[0].copilotOrgPool = true
        try store.saveSettings(edited, expected: first.stamp).get()
        let second = store.load(createIfMissing: false, lastGood: nil)
        let sub = second.config.rings[0].subscriptions[0]
        #expect(sub.isCopilotOrgPool)
        let provider = ProviderFactory.make(sub, config: second.config, env: RingBarEnvironment(home: home.url))
        try #require(provider is StubProvider)
        #expect(!(await provider.fetch()).hasReading)

        edited.rings[0].subscriptions[0].copilotOrgPool = nil
        try store.saveSettings(edited, expected: second.stamp).get()
        #expect(!store.load(createIfMissing: false, lastGood: nil).config.rings[0].subscriptions[0].isCopilotOrgPool)
    }

    @Test func providerReloadSwitchesOutOfPollingMode() {
        var sub = T.sub("copilot", provider: .copilot)
        sub.sources = ["copilot-api"]
        let config = T.config([sub])
        let capped = ProviderInputs(sub, config: config)
        sub.copilotOrgPool = true
        #expect(ProviderInputs(sub, config: config) != capped)
    }
}
