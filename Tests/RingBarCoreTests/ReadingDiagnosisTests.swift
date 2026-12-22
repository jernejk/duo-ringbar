import Foundation
import Testing
@testable import RingBarCore

/// A missing Claude reading must say why and what to do, without repeating anything account-identifying.
struct ReadingDiagnosisTests {
    let now = T.date(2026, 12, 17, 11)
    let claude = SubscriptionConfig(id: "c", provider: .claude, label: "Claude Max 20x", color: "#D97757",
                                    sources: ["usage-guard", "t3-logs"])
    var config: RingBarConfig { T.config([claude]) }

    func unknown(_ issues: [SourceIssue], cli: ClaudeCLIFacts? = nil) -> UsageSnapshot {
        var snap = UsageSnapshot.unknown(source: "usage-guard cache, T3 logs", fetchedAt: now,
                                         reason: issues.map(\.line).joined(separator: "; "))
        snap.sourceIssues = issues
        snap.claudeCLI = cli
        return snap
    }

    let noGuard = SourceIssue(sourceID: "usage-guard", label: "usage-guard cache", kind: .unavailable,
                              reason: "not found at ~/.claude/usage-guard/state.json")
    let noT3 = SourceIssue(sourceID: "t3-logs", label: "T3 logs", kind: .unavailable,
                           reason: "no recent personal Claude rate-limit events")
    let signedIn = ClaudeCLIFacts(version: "2.1.345", loggedIn: true, authMethod: "claude.ai", subscriptionType: "max", homebrew: true)

    @Test func missingEventsAreReportedWithoutInferringInactivity() throws {
        let state = StateBuilder.build(claude, snapshot: unknown([noGuard, noT3], cli: signedIn), config: config, now: now)
        let d = try #require(state.diagnosis)
        #expect(d.cause == "No usable Claude limit event found in T3 in the last 12 h")
        #expect(d.steps.first?.hasPrefix("Run any Claude turn in T3") == true)
        #expect(d.steps.contains { $0.contains("Install its hooks") })
        #expect(d.steps.contains { $0.contains("statusline") })
        #expect(d.steps.last == "If turns run but nothing arrives, update Claude Code (`brew upgrade --cask claude-code@latest`); this Mac has 2.1.345.")
        #expect(d.details.contains("Claude Code 2.1.345 · signed in via claude.ai (max)"))
    }

    @Test func signedOutComesFirst() throws {
        let cli = ClaudeCLIFacts(version: "2.1.0", loggedIn: false)
        let d = try #require(StateBuilder.build(claude, snapshot: unknown([noT3], cli: cli), config: config, now: now).diagnosis)
        #expect(d.cause.contains("signed out"))
        #expect(d.steps == ["Run `claude auth login` in Terminal with your personal subscription. Run a Claude turn in T3. Then choose Refresh Now (⌘R) or Retry."])
    }

    @Test func expiredLoginAndAPIKeyLoginAreNamed() throws {
        var cli = signedIn
        cli.loginExpiresAt = now.addingTimeInterval(-7200)
        let expired = try #require(StateBuilder.build(claude, snapshot: unknown([noT3], cli: cli), config: config, now: now).diagnosis)
        #expect(expired.cause == "Claude Code’s sign-in expired 2 h ago")
        #expect(expired.steps.first?.contains("claude auth login") == true)

        let apiKey = ClaudeCLIFacts(loggedIn: true, authMethod: "api-key")
        let d = try #require(StateBuilder.build(claude, snapshot: unknown([noT3], cli: apiKey), config: config, now: now).diagnosis)
        #expect(d.cause.contains("via api-key") && d.cause.contains("does not report Claude subscription limits"))
    }

    @Test func anAgedOutReadingSaysHowOldAndKeepsTheSignInHint() throws {
        // An unused week can restart unseen, so its old reading is dropped rather than shown as a floor.
        let old = T.snapshot(used: 0, elapsed: 0.4, at: now.addingTimeInterval(-15.5 * 3600))
        let state = StateBuilder.build(claude, snapshot: old, config: config, now: now)
        #expect(state.freshness == .unknown)
        let d = try #require(state.diagnosis)
        #expect(d.cause == "The last reading is 15 h old, past the 12 h limit")
        // Without a CLI answer the sign-in is still offered as the next thing to check.
        #expect(d.steps.last?.contains("claude auth status") == true)
    }

    @Test func aT3BindingProblemIsTheCause() throws {
        let revoked = SourceIssue(sourceID: "t3-logs", label: "T3 logs", kind: .revoked, reason: "T3 instance \"x\" is not a Claude instance")
        let d = try #require(StateBuilder.build(claude, snapshot: unknown([revoked], cli: signedIn), config: config, now: now).diagnosis)
        #expect(d.cause.hasPrefix("Cannot verify T3’s personal Claude account"))
    }

    @Test func aWorkingReadingHasNoDiagnosis() {
        let fresh = T.snapshot(used: 0.2, elapsed: 0.5, at: now.addingTimeInterval(-60))
        #expect(StateBuilder.build(claude, snapshot: fresh, config: config, now: now).diagnosis == nil)
    }

    @Test func otherProvidersGetAGenericDiagnosis() throws {
        let codex = SubscriptionConfig(id: "x", provider: .codex, label: "Codex", color: "#10A37F", sources: ["rollouts"])
        let issue = SourceIssue(sourceID: "rollouts", label: "Codex rollouts", kind: .unavailable, reason: "no recent weekly rate-limit events")
        var snap = UsageSnapshot.unknown(source: "Codex rollouts", fetchedAt: now, reason: issue.line)
        snap.sourceIssues = [issue]
        let d = try #require(StateBuilder.build(codex, snapshot: snap, config: T.config([codex]), now: now).diagnosis)
        #expect(d.details == ["Codex rollouts: no recent weekly rate-limit events"])
        #expect(!d.steps.joined().contains("claude"))
    }

    @Test func theMenuRowLeadsWithTheCauseAndTwoFixes() throws {
        let state = StateBuilder.build(claude, snapshot: unknown([noGuard, noT3], cli: signedIn), config: config, now: now)
        let row = RowPresenter.present(state, now: now, formatter: DisplayFormatter(timeZone: T.brisbane))
        let texts = row.lines.map(\.text)
        #expect(texts.first?.hasPrefix("No reading — No usable Claude limit event found in T3") == true)
        #expect(row.lines.first?.tone == .warning)
        #expect(texts.filter { $0.hasPrefix("Fix ") }.count == 2)
    }
}

/// The CLI's sign-in status is reduced to non-identifying fields before RingBar keeps any of it.
struct ClaudeCLIFactsTests {
    @Test func parsingKeepsOnlyAllowListedFields() {
        let status = Data("""
        {"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max","email":"someone@example.com",
         "orgName":"Example Org","orgId":"0000","loginExpiresAt":"2027-01-01T00:00:00Z","planTier":"x"}
        """.utf8)
        let facts = ClaudeCLIFacts.parse(status: status, version: Data("2.1.345 (Claude Code)\n".utf8), homebrew: false)
        #expect(facts == ClaudeCLIFacts(version: "2.1.345", loggedIn: true, authMethod: "claude.ai", subscriptionType: "max",
                                        loginExpiresAt: ISOTime.parse("2027-01-01T00:00:00Z")))
        #expect(!facts.summary.contains("@") && !facts.summary.contains("Example"))
        #expect(facts.updateCommand == "claude update")
    }

    @Test func freeTextInAnAllowListedFieldIsDropped() {
        let status = Data(#"{"loggedIn":true,"authMethod":"someone@example.com","subscriptionType":"a b c"}"#.utf8)
        let facts = ClaudeCLIFacts.parse(status: status, version: nil, homebrew: false)
        #expect(facts.authMethod == nil && facts.subscriptionType == nil && facts.loggedIn == true)
    }

    @Test func anUnreadableReplyIsAProblemNotACrash() {
        let facts = ClaudeCLIFacts.parse(status: Data("Not logged in".utf8), version: nil, homebrew: false)
        #expect(facts.loggedIn == nil && facts.problem == "sign-in status was unreadable")
    }

    @Test func theProbeReadsASignedOutCLIThatExitsNonZero() async throws {
        let home = try TempHome()
        let script = home.path("bin/claude")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "2.0.9 (Claude Code)"; exit 0; fi
        echo '{"loggedIn":false,"email":"someone@example.com"}'
        exit 1
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let probe = ClaudeCLIProbe(binary: script, home: home.url)
        let facts = await probe.facts(now: Date())
        #expect(facts.loggedIn == false && facts.version == "2.0.9" && facts.problem == nil)
        #expect(facts.summary == "Claude Code 2.0.9 · signed out")
    }

    @Test func aMissingCLIIsReportedAndTheProbeIsThrottled() async {
        let probe = ClaudeCLIProbe(binary: nil, home: URL(fileURLWithPath: "/tmp"))
        let t = Date()
        #expect(await probe.facts(now: t).problem == "Claude Code CLI not found")
        #expect(await probe.facts(now: t.addingTimeInterval(60)).problem == "Claude Code CLI not found")
    }

    @Test func retryBypassesCacheAndRetainedReadingSkipsProbe() async throws {
        let home = try TempHome()
        let script = try home.write("bin/claude", """
        #!/bin/sh
        case "$*" in
          --version) echo "2.0.9 (Claude Code)" ;;
          "auth status --json") echo called >> calls
            if test -f signed; then echo '{"loggedIn":true}'; else echo '{"loggedIn":false}'; fi ;;
          *) exit 2 ;;
        esac
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let now = Date()
        var env = RingBarEnvironment(home: home.url, clock: { now })
        env.claudeProbe = ClaudeCLIProbe(binary: script, home: home.url)
        let config = T.config([T.sub("c", provider: .claude)])
        let coordinator = RefreshCoordinator(config: config, env: env) { _ in }
        await coordinator.refreshNow()
        #expect(await coordinator.states(now: now).first?.snapshot?.claudeCLI?.loggedIn == false)
        try home.write("signed", "")
        await coordinator.refreshNow()
        #expect(await coordinator.states(now: now).first?.snapshot?.claudeCLI?.loggedIn == false)
        await coordinator.refreshNow(manual: true)
        #expect(await coordinator.states(now: now).first?.snapshot?.claudeCLI?.loggedIn == true)
        await coordinator.inject(T.snapshot(used: 0.2, elapsed: 0.5, at: now), for: "c", trusted: true)
        await coordinator.refreshNow(manual: true)
        #expect(await coordinator.states(now: now).first?.diagnosis == nil)
        #expect(try String(contentsOf: home.path("calls"), encoding: .utf8) == "called\ncalled\n")
    }

    @Test func retryJoiningAnAutomaticPollStillRechecksSignIn() async throws {
        struct Waiting: UsageProvider {
            let subscriptionID = "c"
            let gate: AckGate
            func fetch() async -> UsageSnapshot {
                await gate.wait()
                return .unknown(source: "T3 logs", fetchedAt: Date(), reason: "no events")
            }
        }
        let home = try TempHome()
        let script = home.path("bin/claude")
        let probe = ClaudeCLIProbe(binary: script, home: home.url)
        let now = Date()
        #expect(await probe.facts(now: now).loggedIn == nil)
        try home.write("bin/claude", "#!/bin/sh\necho '{\"loggedIn\":true}'\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        var env = RingBarEnvironment(home: home.url, clock: { now })
        env.claudeProbe = probe
        let gate = AckGate()
        let coordinator = RefreshCoordinator(config: T.config([T.sub("c", provider: .claude)]), env: env,
                                             makeProvider: { _, _, _ in Waiting(gate: gate) }) { _ in }
        let automatic = Task { await coordinator.refreshNow() }
        try #require(try await eventually { await gate.arrivals == 1 })
        let retry = Task { await coordinator.refreshNow(manual: true) }
        let joined = try await eventually { await coordinator.joinedPolls == 1 }
        await gate.open()
        await automatic.value
        await retry.value
        #expect(joined)
        #expect(await coordinator.states(now: now).first?.snapshot?.claudeCLI?.loggedIn == true)
    }

    @Test func expiredWindowTriggersProbeEvenWhenRecent() async throws {
        let home = try TempHome()
        let now = Date()
        var env = RingBarEnvironment(home: home.url, clock: { now })
        env.claudeProbe = ClaudeCLIProbe(binary: nil, home: home.url)
        let coordinator = RefreshCoordinator(config: T.config([T.sub("c", provider: .claude)]), env: env) { _ in }
        await coordinator.inject(T.snapshot(used: 0.2, elapsed: 1, at: now.addingTimeInterval(-60)), for: "c", trusted: true)
        await coordinator.refreshNow()
        let state = try #require(await coordinator.states(now: now).first)
        #expect(state.diagnosis?.cause.contains("reset") == true)
        #expect(state.snapshot?.claudeCLI?.problem == "Claude Code CLI not found")
        #expect(state.snapshot?.sourceIssues.isEmpty == false)
    }

    @Test func redirectedClaudeDirectoryStopsProbe() async throws {
        let home = try TempHome()
        let probe = ClaudeCLIProbe(binary: nil, home: home.url)
        try FileManager.default.moveItem(at: home.path(".claude"), to: home.path("original"))
        try FileManager.default.createSymbolicLink(at: home.path(".claude"), withDestinationURL: home.path("original"))
        #expect(await probe.facts(now: Date()).problem == "Cannot verify the personal ~/.claude directory")
    }

    @Test func identifierShapedValuesAreNotDisplayed() {
        let status = Data(#"{"loggedIn":true,"authMethod":"private-id","subscriptionType":"someone.name"}"#.utf8)
        let facts = ClaudeCLIFacts.parse(status: status, version: Data("user 123.45".utf8), homebrew: false)
        #expect(facts.summary == "signed in")
    }
}
