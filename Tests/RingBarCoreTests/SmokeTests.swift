import Testing
@testable import RingBarCore
@Test func builtInDefaultDecodes() { #expect(RingBarConfig.builtInDefault.rings.count == 1) }
