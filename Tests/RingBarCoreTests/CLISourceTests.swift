import Foundation
import Synchronization
import Testing
@testable import RingBarCore

struct CLISourceParsingTests {
    let now = ISOTime.parse("2026-11-14T06:05:00.000Z")!

    @Test func grokBillingReadsTheWeeklyPool() throws {
        let reply = #"{"config":{"creditUsagePercent":15.0,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","start":"2026-11-11T03:04:46.908+00:00","end":"2026-11-18T03:04:46.908+00:00"},"prepaidBalance":{"val":0},"isUnifiedBillingUser":true},"subscription_tier":"SuperGrok Plus"}"#
        let r = try GrokBilling.reading(from: Data(reply.utf8), now: now, label: "Grok billing")
        #expect(r.usedFraction == 0.15)
        #expect(r.plan == "SuperGrok Plus")
        #expect(r.window?.end == ISOTime.parse("2026-11-18T03:04:46.908Z"))
        #expect(r.window.map { abs($0.duration - 7 * 86_400) < 1 } == true)
        #expect(ReadingValidator.problem(r, now: now) == nil)
    }

    @Test func grokBillingWithoutAUsageValueIsRejected() {
        #expect(throws: AppServerError.self) {
            try GrokBilling.reading(from: Data(#"{"config":{}}"#.utf8), now: now, label: "g")
        }
    }

    @Test func copilotPremiumQuotaIsUsedAgainstTheMonthlyReset() throws {
        let reply = #"{"copilot_plan":"individual_max","quota_reset_date":"2026-12-01","quota_reset_date_utc":"2026-12-01T00:00:00.000Z","quota_snapshots":{"chat":{"entitlement":0,"remaining":0,"percent_remaining":100.0,"unlimited":true},"premium_interactions":{"entitlement":20000,"remaining":4855,"percent_remaining":24.2,"unlimited":false,"timestamp_utc":"2026-11-14T06:04:41.717Z"}}}"#
        let r = try CopilotQuota.reading(from: Data(reply.utf8), now: now, label: "GitHub Copilot API")
        #expect(abs(r.usedFraction - 0.75725) < 1e-9)
        #expect(r.plan == "individual_max")
        #expect(r.observedAt == ISOTime.parse("2026-11-14T06:04:41.717Z"))
        #expect(r.window?.start == ISOTime.parse("2026-11-01T00:00:00Z"))
        #expect(r.window?.end == ISOTime.parse("2026-12-01T00:00:00Z"))
        #expect(ReadingValidator.problem(r, now: now) == nil)
    }

    @Test func unlimitedCopilotReadsAsUnlimited() throws {
        let reply = #"{"quota_reset_date_utc":"2026-12-01T00:00:00.000Z","quota_snapshots":{"premium_interactions":{"unlimited":true}}}"#
        let r = try CopilotQuota.reading(from: Data(reply.utf8), now: now, label: "c")
        #expect(r.unlimited)
        #expect(r.usedFraction == 0)
    }

    @Test func copilotWithoutPremiumQuotaIsRejected() {
        #expect(throws: AppServerError.self) {
            try CopilotQuota.reading(from: Data(#"{"quota_snapshots":{}}"#.utf8), now: now, label: "c")
        }
    }
}

struct ThrottledReadingTests {
    let now = ISOTime.parse("2026-11-14T06:05:00.000Z")!

    func reading(_ used: Double, at date: Date) -> SourceReading {
        SourceReading(usedFraction: used, window: .fixed(end: date.addingTimeInterval(86_400), length: 7 * 86_400),
                      observedAt: date, source: "cli")
    }

    @Test func callsAtMostOncePerIntervalAndKeepsTheLastGoodReading() async {
        let throttle = ThrottledReading(minInterval: 900)
        let calls = Mutex(0)
        let first = await throttle.read(now: now) { calls.withLock { $0 += 1 }; return reading(0.2, at: now) }
        let cached = await throttle.read(now: now.addingTimeInterval(300)) { calls.withLock { $0 += 1 }; return reading(0.9, at: now) }
        #expect(calls.withLock { $0 } == 1)
        #expect(first == cached)

        let later = now.addingTimeInterval(1_000)
        let failed = await throttle.read(now: later) { calls.withLock { $0 += 1 }; throw AppServerError.timedOut }
        #expect(calls.withLock { $0 } == 2)
        guard case .reading(let kept) = failed else {
            Issue.record("a failed call must keep the last good reading")
            return
        }
        #expect(kept.usedFraction == 0.2)
        #expect(kept.note?.contains("last call failed") == true)
    }

    @Test func aFirstFailureIsUnavailable() async {
        let throttle = ThrottledReading(minInterval: 900)
        let outcome = await throttle.read(now: now) { throw AppServerError.closed }
        guard case .unavailable = outcome else {
            Issue.record("expected unavailable, got \(outcome)")
            return
        }
    }
}

struct CLISourceConfigTests {
    @Test func cliSourcesAreValidButNeverDefault() throws {
        let home = try TempHome()
        var codex = T.sub("x", provider: .codex)
        codex.sources = ["rollouts", "app-server"]
        var copilot = T.sub("c", provider: .copilot)
        copilot.sources = ["copilot-api"]
        var grok = T.sub("g", provider: .grok)
        grok.sources = ["grok-billing"]
        var agy = T.sub("a", provider: .antigravity)
        agy.sources = ["agy"]
        #expect(ConfigValidator.validate(T.config([codex, copilot, grok, agy]), home: home.url).isEmpty)
        #expect(ProviderKind.optInSourceIDs == ["app-server", "copilot-api", "grok-billing", "grok-cache", "agy", "claude-cli"])
        #expect(ProviderKind.deferredSourceIDs == ["oauth"])

        #expect(ProviderKind.codex.defaultSourceIDs == ["rollouts", "usage-guard"])
        #expect(ProviderKind.copilot.defaultSourceIDs == ["usage-guard"])
        #expect(ProviderKind.grok.defaultSourceIDs.isEmpty)
        #expect(ProviderKind.antigravity.defaultSourceIDs == ["usage-guard"])
    }

    @Test func cliSourcesStayOnTheirOwnProvider() throws {
        let home = try TempHome()
        var claude = T.sub("c", provider: .claude)
        claude.sources = ["grok-billing"]
        let messages = ConfigValidator.validate(T.config([claude]), home: home.url).map(\.message)
        #expect(messages.contains { $0.contains("not valid for provider claude") })
    }
}

struct CLIRunnerTests {
    @Test func childOnlyReceivesAllowlistedEnvironment() async throws {
        let home = try TempHome()
        let key = "RINGBAR_TEST_PARENT_ONLY"
        setenv(key, "planted", 1)
        defer { unsetenv(key) }
        #expect(ProcessInfo.processInfo.environment[key] == "planted")
        let data = try await CLIRunner.output(binary: URL(fileURLWithPath: "/usr/bin/env"), arguments: [],
                                             home: home.url, directory: home.url.path, timeout: 5)
        let environment = String(decoding: data, as: UTF8.self).split(separator: "\n")
        let keys = Set(environment.compactMap { $0.split(separator: "=", maxSplits: 1).first.map(String.init) })
        #expect(keys.isSubset(of: ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "PATH", "NO_COLOR", "TERM"]))
        #expect(environment.contains("HOME=\(home.url.path)"))
        #expect(environment.contains("PATH=/usr/bin:/bin:/usr/sbin:/sbin"))
        #expect(environment.contains("NO_COLOR=1") && environment.contains("TERM=dumb"))
    }

    @Test func refusesInvalidBinaryAndWorkingDirectory() async throws {
        let home = try TempHome()
        let client = try home.write(".codex-client/tool", "")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: client.path)
        try home.symlink("alias", to: client.path)
        let ordinary = try home.write("non-executable", "")
        try home.symlink("relative-env", to: "/usr/bin/env")
        let relative = URL(fileURLWithPath: "relative-env", relativeTo: home.url)
        for binary in [home.path("alias"), ordinary, home.url, relative] {
            await #expect(throws: CLIRunner.Failure.invalidBinary) {
                try await CLIRunner.output(binary: binary, arguments: [], home: home.url, directory: home.url.path, timeout: 5)
            }
        }
        for directory in [client.deletingLastPathComponent().path, ordinary.path, "relative", home.path("absent").path] {
            await #expect(throws: CLIRunner.Failure.invalidDirectory) {
                try await CLIRunner.output(binary: URL(fileURLWithPath: "/usr/bin/env"), arguments: [],
                                           home: home.url, directory: directory, timeout: 5)
            }
        }
    }

    @Test func refusesOversizedOutput() async throws {
        let home = try TempHome()
        await #expect(throws: CLIRunner.Failure.outputTooLarge) {
            try await CLIRunner.output(binary: URL(fileURLWithPath: "/bin/dd"),
                                       arguments: ["if=/dev/zero", "bs=1048576", "count=5"],
                                       home: home.url, directory: home.url.path, timeout: 5)
        }
    }

    @Test func usageSourcesDoNotDisplayRawRPCErrorText() async throws {
        let home = try TempHome()
        let executable = try home.write("bin/rpc", """
            #!/bin/sh
            IFS= read -r request
            printf '%s\\n' '{"id":0,"error":{"message":"untrusted reply value"}}'
            """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let codex = CodexAppServerSource(client: CodexAppServerClient(binary: executable, codexHome: home.path(".codex"), personalHome: home.url))
        let grok = GrokBillingSource(grok: executable, home: home.url)
        for source in [codex, grok] as [any UsageSource] {
            #expect(await source.read(now: Date()) == .unavailable("CLI refused the usage request"))
        }
    }

    @Test func refusesAnUnsuccessfulExitEvenWithOutput() async throws {
        let home = try TempHome()
        await #expect(throws: CLIRunner.Failure.exit(2)) {
            try await CLIRunner.output(binary: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo reply; exit 2"],
                                       home: home.url, directory: home.url.path, timeout: 5)
        }
    }
}
