import Foundation
import Testing
@testable import RingBarCelebrations
import RingBarCore

struct LaunchOrbitTests {
    private let launch: [ModelFamily] = [.luna, .terra, .sol, .astra]

    @Test func lunaPassesInFrontThenBehindItsPlanet() {
        for group in [launch, Array(launch.reversed()), [.terra, .luna]] {
            var transits = 0, eclipses = 0
            for frame in 0...336 {
                let time = Double(frame) / 60
                let earth = LaunchOrbit(.terra, group: group, time: time)
                let moon = LaunchOrbit(.luna, group: group, time: time)
                #expect(moon.scale <= earth.scale * 0.32)
                guard time > 1.6 else { continue }
                #expect(moon.scale > earth.scale * 0.27)

                let dx = moon.position.x - earth.position.x, dy = moon.position.y - earth.position.y
                let distance = hypot(dx, dy)
                // Globe radii in the source art are 60 points. Test the parts of the
                // path that actually overlap, after undoing the common screen tilt.
                let height = dy * cos(LaunchOrbit.tilt) - dx * sin(LaunchOrbit.tilt)
                if distance < 60 * (moon.scale + earth.scale) {
                    #expect((moon.z > earth.z) == (height < 0))
                    if distance < 60 * (earth.scale - moon.scale) {
                        if height < 0 { transits += 1 } else { eclipses += 1 }
                    }
                }
            }
            #expect(transits > 0 && eclipses > 0)
        }
    }

    @Test func lunaWaitsForTerraEvenWhenListedFirst() {
        for group in [launch, [.luna, .sol, .astra, .terra]] {
            let arrival = 0.18 * Double(group.firstIndex(of: .terra)!)
            #expect(LaunchOrbit(.terra, group: group, time: arrival + 0.1).scale > 0)
            #expect(LaunchOrbit(.luna, group: group, time: arrival + 0.1).scale == 0)
            #expect(LaunchOrbit(.luna, group: group, time: arrival + 0.3).scale > 0)
        }
        let solo = LaunchOrbit(.luna, group: [.luna], time: 2.1)
        let withoutTerra = LaunchOrbit(.luna, group: [.sol, .luna], time: 2.1)
        #expect(solo.scale > 0.9)
        #expect(withoutTerra.scale > 0.35 && withoutTerra.scale < 0.6)
    }

    @Test func sizeAndDepthFollowTheSamePlaneAsSol() {
        for frame in 100...300 {
            let time = Double(frame) / 60
            let sun = LaunchOrbit(.sol, group: launch, time: time)
            let earth = LaunchOrbit(.terra, group: launch, time: time)
            let height = earth.position.y * cos(LaunchOrbit.tilt) - earth.position.x * sin(LaunchOrbit.tilt)
            #expect((earth.z > sun.z) == (height < 0))
            #expect((earth.scale > 0.85) == (height < 0))
        }
    }
}
