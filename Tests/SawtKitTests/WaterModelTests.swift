import Testing
@testable import SawtKit

@Suite struct WaterModelTests {
    private func pool(calm: Bool = false, seconds: Double = 2, level: Double = 0) -> WaterModel {
        var water = WaterModel(calm: calm)
        water.become(.pool)
        water.advance(by: seconds, level: level)
        return water
    }

    private var main: Int { WaterModel.mainIndex }

    @Test func aQuietPoolIsWiderThanItIsTall() {
        let blobs = pool().blobs
        let span = blobs.last!.x - blobs.first!.x
        let tallest = blobs.map(\.halfHeight).max()!
        #expect(span > 180)
        #expect(tallest < 32)
        #expect(blobs[main].halfHeight > blobs[1].halfHeight)
    }

    /// Frost draws blobs with no melting between them, so any gap is a hole.
    @Test(arguments: [0, 0.5, 1])
    func aPoolHasNoGapsSoItReadsAsOneShape(level: Double) {
        let blobs = pool(level: level).blobs
        for (left, right) in zip(blobs, blobs.dropFirst()) {
            let gap = (right.x - left.x) - left.halfWidth - right.halfWidth
            #expect(gap < 0)
        }
    }

    @Test func aLouderVoiceRaisesThePool() {
        let quiet = pool(level: 0).blobs[main].halfHeight
        let loud = pool(level: 1).blobs[main].halfHeight
        #expect(loud > quiet + 12)
    }

    @Test func aLouderVoiceMakesBiggerWaves() {
        func spread(level: Double) -> Double {
            let heights = pool(level: level).blobs.map(\.y)
            return heights.max()! - heights.min()!
        }
        #expect(spread(level: 1) > spread(level: 0) + 10)
    }

    @Test func theVoiceReachesTheMiddleFirstAndRunsOutward() {
        let near = main + 1
        let far = main + 5
        var water = pool(seconds: 2)
        let restNear = water.blobs[near].halfHeight
        let restFar = water.blobs[far].halfHeight
        water.advance(by: 0.25, level: 1)
        water.advance(by: 0.15, level: 0)
        let earlyNear = water.blobs[near].halfHeight
        let earlyFar = water.blobs[far].halfHeight
        water.advance(by: 0.85, level: 0)
        let lateNear = water.blobs[near].halfHeight
        let lateFar = water.blobs[far].halfHeight

        #expect(earlyNear > restNear + 4)
        #expect(abs(earlyFar - restFar) < 2.5)
        #expect(lateFar > restFar + 2.5)
        #expect(abs(lateNear - restNear) < 3)
    }

    @Test func gatheringLeavesOneBeadThenStops() {
        var water = pool(level: 0.5)
        water.become(.bead)
        #expect(!water.isSettled)
        water.advance(by: 2.5, level: 0)
        let blobs = water.blobs
        #expect(water.isSettled)
        #expect(abs(blobs[main].halfWidth - 25) < 0.5)
        #expect(abs(blobs[main].halfHeight - 28) < 0.5)
        for (index, blob) in blobs.enumerated() where index != main {
            #expect(abs(blob.x) < 0.5)
            #expect(blob.halfWidth < 3.5)
        }
    }

    @Test func aPoolNeverSettles() {
        #expect(!pool(seconds: 6).isSettled)
    }

    @Test func aSecondHoldStartsFresh() {
        var second = pool(level: 1)
        second.become(.dry)
        second.become(.pool)
        var fresh = WaterModel()
        fresh.become(.pool)
        for _ in 0..<12 {
            second.advance(by: 1.0 / 60, level: 0)
            fresh.advance(by: 1.0 / 60, level: 0)
        }
        #expect(second.blobs == fresh.blobs)
    }

    @Test func aPuddleHasRoomBeforeItsMessageShows() {
        var water = WaterModel()
        water.become(.puddle(halfWidth: 110))
        #expect(water.textOpacity == 0)
        for _ in 0..<90 {
            water.advance(by: 1.0 / 60, level: 0)
            if water.textOpacity > 0 {
                #expect(water.blobs[main].halfWidth >= 105)
            }
        }
        #expect(abs(water.blobs[main].halfWidth - 110) < 0.5)
        #expect(abs(water.blobs[main].halfHeight - 23) < 0.5)
        #expect(water.textOpacity == 1)
    }

    @Test func aPuddleSwallowsItsOtherBlobs() {
        var water = WaterModel()
        water.become(.puddle(halfWidth: 110))
        water.advance(by: 2, level: 0)
        for (index, blob) in water.blobs.enumerated() where index != main {
            #expect(abs(blob.x) + blob.halfWidth < 110)
        }
    }

    @Test func theSameMessageAgainKeepsItsText() {
        var water = WaterModel()
        water.become(.puddle(halfWidth: 100))
        water.advance(by: 2, level: 0)
        water.become(.puddle(halfWidth: 100))
        #expect(water.textOpacity == 1)
    }

    @Test func aMessageFadesInAndNothingSettlesUntilItHas() {
        var water = WaterModel()
        water.become(.puddle(halfWidth: 100))
        water.advance(by: 2, level: 0)
        #expect(water.isSettled)

        // A next message of nearly the same width leaves the water with nothing to do.
        water.become(.puddle(halfWidth: 100.1))
        water.advance(by: 1.0 / 60, level: 0)
        #expect(water.textOpacity > 0 && water.textOpacity < 1)
        #expect(!water.isSettled)
        water.advance(by: 1, level: 0)
        #expect(water.textOpacity == 1)
        #expect(water.isSettled)
    }

    @Test func reducedMotionHoldsThePoolStill() {
        var water = pool(calm: true, seconds: 3)
        let before = water.blobs
        water.advance(by: 1, level: 0)
        #expect(before == water.blobs)
    }

    @Test func reducedMotionHoldsThePoolAtOneLevelWhateverTheVoice() {
        let quiet = pool(calm: true, seconds: 0.1, level: 0).blobs
        #expect(quiet == pool(calm: true, seconds: 0.1, level: 1).blobs)
        // The middle and halfway out, because the voice reaches each at its own time.
        #expect(abs(quiet[main].halfHeight - 32.1) < 0.01)
        #expect(abs(quiet[main + 3].halfHeight - 29.39) < 0.01)
    }

    @Test func aCalmPoolHasNothingToAnimate() {
        #expect(pool(calm: true, seconds: 0.1).isSettled)
    }

    @Test func reducedMotionChangesShapeWithoutFlowing() {
        var water = WaterModel(calm: true)
        water.become(.bead)
        water.advance(by: 1.0 / 30, level: 0)
        #expect(water.blobs[main].halfWidth == 25)
        #expect(water.blobs[main].halfHeight == 28)
        #expect(water.isSettled)
        water.become(.puddle(halfWidth: 90))
        water.advance(by: 1.0 / 30, level: 0)
        #expect(water.blobs[main].halfWidth == 90)
        #expect(water.textOpacity == 1)
    }

    @Test func reducedMotionLetsTheBeadFadeWithoutRunning() {
        var water = WaterModel(calm: true)
        water.become(.bead)
        water.advance(by: 2, level: 0)
        water.become(.running)
        water.advance(by: 2, level: 0)
        #expect(abs(water.blobs[main].y) < 0.5)
    }

    @Test func theRunningBeadLeavesDownward() {
        var water = WaterModel()
        water.become(.bead)
        water.advance(by: 2, level: 0)
        water.become(.running)
        water.advance(by: 0.25, level: 0)
        #expect(water.blobs[main].y < -20)
        #expect(abs(water.blobs[main].x) < 0.5)
    }

    @Test func theFrameRateDoesNotChangeTheWave() {
        func run(frames: Int) -> [WaterModel.Blob] {
            var water = WaterModel()
            water.become(.pool)
            for frame in 0..<frames {
                let time = 2 * Double(frame) / Double(frames)
                water.advance(by: 2.0 / Double(frames), level: (0.5..<0.75).contains(time) ? 1 : 0)
            }
            return water.blobs
        }
        for (slow, fast) in zip(run(frames: 120), run(frames: 240)) {
            #expect(abs(slow.x - fast.x) < 0.01)
            #expect(abs(slow.halfHeight - fast.halfHeight) < 0.01)
        }
    }

    @Test func dryWaterHasNoSizeAndNothingToAnimate() {
        var water = pool()
        water.become(.dry)
        #expect(water.isSettled)
        #expect(water.blobs.allSatisfy { $0.halfWidth == 0 && $0.halfHeight == 0 })
    }
}
