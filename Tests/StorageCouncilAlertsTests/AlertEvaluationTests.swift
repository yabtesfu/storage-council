import Foundation
import Testing
@testable import StorageCouncilAlerts

private let gb: Int64 = 1_000_000_000

private func reading(_ available: Int64, total: Int64 = 245 * gb) -> CapacityReading {
    CapacityReading(totalBytes: total, availableBytes: available, date: Date(timeIntervalSince1970: 0))
}

/// Feeds readings through the evaluator and collects what each one would notify.
private func notifications(_ available: [Int64?]) -> [AlertLevel?] {
    var state = AlertState()
    return available.map { bytes in
        let decision = evaluateAlert(reading: bytes.map { reading($0) }, state: state)
        state = decision.state
        return decision.notification
    }
}

@Suite struct AlertEvaluationTests {
    @Test func defaultThresholds() {
        #expect(AlertThresholds.standard.warningBytes == 20 * gb)
        #expect(AlertThresholds.standard.criticalBytes == 10 * gb)
        #expect(AlertThresholds.standard.rearmMarginBytes == 2 * gb)
    }

    @Test func crossingNotifiesOnce() {
        #expect(notifications([30 * gb, 19 * gb, 18 * gb, 19 * gb]) == [nil, .warning, nil, nil])
    }

    @Test func thresholdItselfIsNotBelow() {
        #expect(notifications([20 * gb]) == [nil])
        #expect(notifications([20 * gb - 1]) == [.warning])
        #expect(notifications([10 * gb]) == [.warning])
        #expect(notifications([10 * gb - 1]) == [.critical])
    }

    @Test func worseningNotifiesTheNextLevelOnce() {
        #expect(notifications([19 * gb, 9 * gb, 8 * gb]) == [.warning, .critical, nil])
    }

    @Test func jumpingPastBothNotifiesOnlyCritical() {
        #expect(notifications([30 * gb, 5 * gb, 15 * gb]) == [nil, .critical, nil])
    }

    @Test func recoveryShortOfTheMarginDoesNotRearm() {
        #expect(notifications([19 * gb, 22 * gb - 1, 19 * gb]) == [.warning, nil, nil])
        #expect(notifications([9 * gb, 12 * gb - 1, 9 * gb]) == [.critical, nil, nil])
    }

    @Test func clearingThenCrossingAgainNotifiesAgain() {
        #expect(notifications([19 * gb, 22 * gb, 19 * gb]) == [.warning, nil, .warning])
        #expect(notifications([9 * gb, 12 * gb, 9 * gb]) == [.critical, nil, .critical])
    }

    @Test func missingReadingKeepsState() {
        #expect(notifications([nil, 19 * gb, nil, 19 * gb]) == [nil, .warning, nil, nil])
    }

    @Test func impossibleReadingIsTreatedAsMissing() {
        let state = AlertState(notified: .warning)
        for bad in [reading(-1), reading(5 * gb, total: 0), reading(30 * gb, total: 20 * gb)] {
            let decision = evaluateAlert(reading: bad, state: state)
            #expect(decision.state == state)
            #expect(decision.notification == nil)
        }
    }

    @Test func stateSurvivesEncoding() throws {
        let state = AlertState(notified: .critical)
        let data = try JSONEncoder().encode(state)
        let value1 = try JSONDecoder().decode(AlertState.self, from: data)
        #expect(value1 == state)
    }

    @Test func rejectsInconsistentThresholds() {
        #expect(AlertThresholds(warningBytes: 10, criticalBytes: 20, rearmMarginBytes: 1) == nil)
        #expect(AlertThresholds(warningBytes: 20, criticalBytes: -1, rearmMarginBytes: 1) == nil)
        #expect(AlertThresholds(warningBytes: 20, criticalBytes: 10, rearmMarginBytes: -1) == nil)
        #expect(AlertThresholds(warningBytes: .max, criticalBytes: 10, rearmMarginBytes: 1) == nil)
    }
}
