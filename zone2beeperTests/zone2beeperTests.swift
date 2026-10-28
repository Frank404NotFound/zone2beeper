import Foundation
import Testing
@testable import zone2beeper

struct HeartRateAlertEvaluatorTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func sample(
        _ evaluator: inout HeartRateAlertEvaluator, _ bpm: Double, _ seconds: TimeInterval,
        low: Double = 120, high: Double = 140
    ) -> HeartRateAlert? {
        let date = start.addingTimeInterval(seconds)
        return evaluator.evaluate(bpm: bpm, sampleDate: date, now: date, low: low, high: high)
    }

    @Test func targetBoundariesAreInclusiveAndCustomizable() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 120, 0) == nil)
        #expect(sample(&evaluator, 140, 15) == nil)
        #expect(sample(&evaluator, 110, 30, low: 100, high: 110) == nil)
        #expect(sample(&evaluator, 111, 31, low: 100, high: 110) == nil)
        #expect(sample(&evaluator, 111, 46, low: 100, high: 110) == .slowDown(111))
    }

    @Test func alertsOnlyAfterSustainedReadings() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 119, 0) == nil)
        #expect(sample(&evaluator, 119, 14) == nil)
        #expect(sample(&evaluator, 119, 15) == .speedUp(119))
    }

    @Test func gapsAndStaleSamplesResetSustainedPeriod() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 110, 0) == nil)
        #expect(sample(&evaluator, 110, 31) == nil)
        #expect(sample(&evaluator, 110, 46) == .speedUp(110))
        let old = start.addingTimeInterval(47)
        #expect(evaluator.evaluate(bpm: 110, sampleDate: old, now: old.addingTimeInterval(31), low: 120, high: 140) == nil)
        #expect(sample(&evaluator, 110, 80) == nil)
        #expect(sample(&evaluator, 110, 95) == .speedUp(110))
    }

    @Test func duplicateSamplesDoNotAdvanceTheTimer() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 110, 0) == nil)
        #expect(evaluator.evaluate(bpm: 110, sampleDate: start, now: start.addingTimeInterval(20), low: 120, high: 140) == nil)
        #expect(sample(&evaluator, 110, 15) == .speedUp(110))
    }

    @Test func futureAndOutOfOrderReadingsAreIgnored() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 110, 10) == nil)
        #expect(evaluator.evaluate(bpm: 110, sampleDate: start.addingTimeInterval(30), now: start.addingTimeInterval(20), low: 120, high: 140) == nil)
        #expect(sample(&evaluator, 110, 20) == nil)
        #expect(sample(&evaluator, 110, 19) == nil)
        #expect(sample(&evaluator, 110, 35) == .speedUp(110))
    }

    @Test func failedSpeechDoesNotStartCooldown() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 110, 0) == nil)
        #expect(sample(&evaluator, 110, 15) == .speedUp(110))
        // The caller records the alert only after audio starts successfully.
        #expect(sample(&evaluator, 110, 16) == .speedUp(110))
        #expect(sample(&evaluator, 130, 17) == nil)
    }

    @Test func signalLossResetsSustainedTimeButKeepsReturnConfirmation() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 110, 0) == nil)
        #expect(sample(&evaluator, 110, 15) == .speedUp(110))
        evaluator.recordSpoken(.speedUp(110), at: start.addingTimeInterval(15))
        evaluator.invalidateSampleHistory()
        #expect(sample(&evaluator, 110, 50) == nil)
        #expect(sample(&evaluator, 130, 51) == .inRange(130))
    }

    @Test func cooldownAndReturnToRange() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 110, 0) == nil)
        #expect(sample(&evaluator, 110, 15) == .speedUp(110))
        evaluator.recordSpoken(.speedUp(110), at: start.addingTimeInterval(15))
        #expect(sample(&evaluator, 110, 30) == nil)
        #expect(sample(&evaluator, 130, 31) == .inRange(130))
        evaluator.recordSpoken(.inRange(130), at: start.addingTimeInterval(31))
        #expect(sample(&evaluator, 110, 32) == nil)
        #expect(sample(&evaluator, 110, 47) == nil)
        #expect(sample(&evaluator, 110, 75) == .speedUp(110))
    }

    @Test func oppositeDirectionCanAlertDuringCooldown() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 110, 0) == nil)
        #expect(sample(&evaluator, 110, 15) == .speedUp(110))
        evaluator.recordSpoken(.speedUp(110), at: start.addingTimeInterval(15))
        #expect(sample(&evaluator, 150, 16) == nil)
        #expect(sample(&evaluator, 150, 31) == .slowDown(150))
    }

    @Test func periodicAnnouncementRequiresTwoMinutesWithoutSpeech() {
        var evaluator = HeartRateAlertEvaluator(startedAt: start)
        #expect(sample(&evaluator, 130, 119) == nil)
        #expect(sample(&evaluator, 130, 120) == .current(130))
        evaluator.recordSpoken(.current(130), at: start.addingTimeInterval(120))
        #expect(sample(&evaluator, 130, 121) == nil)
    }
}
