import Testing
@testable import MCASensing

@Suite struct TakeoverDetectorTests {
    private func armed() -> TakeoverDetector {
        var detector = TakeoverDetector()
        detector.arm(at: 10)
        return detector
    }

    private func register(_ input: TakeoverDetector.Input, at time: Double, in detector: inout TakeoverDetector) -> Bool {
        detector.register(input, at: time)
    }

    @Test func nothingIsATakeoverBeforeArmingOrDuringTheGraceSecond() {
        var idle = TakeoverDetector()
        #expect(!register(.click, at: 100, in: &idle))
        var detector = armed()
        #expect(!register(.click, at: 10.9, in: &detector))
        #expect(register(.click, at: 11, in: &detector))
    }

    @Test(arguments: [TakeoverDetector.Input.click, .key])
    func aClickOrAKeyTakesOverOnce(input: TakeoverDetector.Input) {
        var detector = armed()
        #expect(register(input, at: 12, in: &detector))
        #expect(!register(input, at: 13, in: &detector))
    }

    @Test func brushingTheTrackpadIsNotATakeover() {
        var detector = armed()
        #expect(!register(.ignored, at: 12, in: &detector))
        #expect(!register(.move(distance: 40), at: 12, in: &detector))
        // Slow drift: never much within one window.
        for step in 1...20 { #expect(!register(.move(distance: 20), at: 12 + Double(step) * 0.31, in: &detector)) }
    }

    @Test func aDeliberateMovementTakesOver() {
        var detector = armed()
        #expect(!register(.move(distance: 25), at: 12, in: &detector))
        #expect(register(.move(distance: 25), at: 12.1, in: &detector))
    }

    @Test func armingAgainKeepsTheGraceButForgetsTheMovement() {
        var detector = armed()
        #expect(!register(.move(distance: 30), at: 12, in: &detector))
        detector.arm(at: 12.05)
        #expect(!register(.move(distance: 30), at: 12.1, in: &detector))
        #expect(register(.click, at: 12.2, in: &detector))
    }

    /// While they are talking, a hand that moves the mouse only points at things.
    @Test func movesMayBeLeftOut() {
        var detector = armed()
        detector.arm(at: 12, forMoves: false)
        #expect(!register(.move(distance: 100), at: 13, in: &detector))
        // It has not stopped yet when they fall silent.
        detector.arm(at: 14)
        #expect(!register(.move(distance: 100), at: 14.5, in: &detector))
        #expect(register(.move(distance: 100), at: 15, in: &detector))

        var clicked = armed()
        clicked.arm(at: 12, forMoves: false)
        #expect(register(.click, at: 12.1, in: &clicked))
    }

    @Test func disarmingEndsIt() {
        var detector = armed()
        detector.disarm()
        #expect(!register(.click, at: 20, in: &detector))
    }
}
