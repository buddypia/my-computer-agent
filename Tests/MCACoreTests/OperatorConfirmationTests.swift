import Testing
@testable import MCACore

@Suite struct OperatorConfirmationTests {
    @Test(arguments: [true, false])
    func ordinaryInputsAreNeverConfirmed(automatic: Bool) {
        #expect(OperatorConfirmation.required(for: .none, actsWithoutAsking: automatic) == .none)
    }

    @Test(arguments: [true, false])
    func moneyAlwaysWaitsForAButton(automatic: Bool) {
        #expect(OperatorConfirmation.required(for: .pay, actsWithoutAsking: automatic) == .ask(spoken: false))
    }

    @Test(arguments: [OperatorEffect.run, .install, .permission, .send, .delete])
    func otherEffectsCountDownOrAsk(effect: OperatorEffect) {
        #expect(OperatorConfirmation.required(for: effect, actsWithoutAsking: true) == .countdown(seconds: 2.5))
        #expect(OperatorConfirmation.required(for: effect, actsWithoutAsking: false) == .ask(spoken: true))
    }
}
