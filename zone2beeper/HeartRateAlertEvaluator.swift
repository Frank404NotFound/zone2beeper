import Foundation

nonisolated enum HeartRateAlert: Equatable {
    case speedUp(Double)
    case slowDown(Double)
    case inRange(Double)
    case current(Double)

    var message: String {
        let bpm: Double
        let prefix: String
        switch self {
        case .speedUp(let value):
            bpm = value
            prefix = "speed up"
        case .slowDown(let value):
            bpm = value
            prefix = "slow down"
        case .inRange(let value):
            bpm = value
            prefix = "in range"
        case .current(let value):
            bpm = value
            prefix = "current heart rate"
        }
        return "\(prefix), \(bpm.formatted(.number.precision(.fractionLength(0)))) BPM"
    }
}

/// Evaluates new samples only; no HealthKit or audio dependencies are needed.
nonisolated struct HeartRateAlertEvaluator {
    static let sustainedDuration: TimeInterval = 15
    static let alertCooldown: TimeInterval = 60
    static let announcementInterval: TimeInterval = 120
    static let staleSampleLimit: TimeInterval = 30

    private enum Direction {
        case low, high
    }

    private var direction: Direction?
    private var directionStart: Date?
    private var lastSampleDate: Date?
    private var lastAlertDirection: Direction?
    private var lastOutOfRangeAlert: Date?
    private var lastSpoken: Date
    private var needsInRangeConfirmation = false

    init(startedAt: Date) {
        lastSpoken = startedAt
    }

    mutating func invalidateSampleHistory() {
        direction = nil
        directionStart = nil
        lastSampleDate = nil
    }

    mutating func evaluate(
        bpm: Double, sampleDate: Date, now: Date, low: Double, high: Double
    ) -> HeartRateAlert? {
        let age = now.timeIntervalSince(sampleDate)
        guard age >= 0, age <= Self.staleSampleLimit else {
            invalidateSampleHistory()
            return nil
        }

        if let previous = lastSampleDate {
            guard sampleDate > previous else { return nil }
            if sampleDate.timeIntervalSince(previous) > Self.staleSampleLimit {
                invalidateSampleHistory()
            }
        }
        lastSampleDate = sampleDate

        let newDirection: Direction? = bpm < low ? .low : (bpm > high ? .high : nil)
        guard let newDirection else {
            direction = nil
            directionStart = nil
            if needsInRangeConfirmation { return .inRange(bpm) }
            if now.timeIntervalSince(lastSpoken) >= Self.announcementInterval {
                return .current(bpm)
            }
            return nil
        }

        if direction != newDirection {
            direction = newDirection
            directionStart = sampleDate
        }
        guard let directionStart,
              sampleDate.timeIntervalSince(directionStart) >= Self.sustainedDuration else {
            return nil
        }
        if lastAlertDirection == newDirection, let lastOutOfRangeAlert,
           now.timeIntervalSince(lastOutOfRangeAlert) < Self.alertCooldown {
            return nil
        }
        return newDirection == .low ? .speedUp(bpm) : .slowDown(bpm)
    }

    mutating func recordSpoken(_ alert: HeartRateAlert, at date: Date) {
        lastSpoken = date
        switch alert {
        case .speedUp:
            lastAlertDirection = .low
            lastOutOfRangeAlert = date
            needsInRangeConfirmation = true
        case .slowDown:
            lastAlertDirection = .high
            lastOutOfRangeAlert = date
            needsInRangeConfirmation = true
        case .inRange:
            needsInRangeConfirmation = false
        case .current:
            break
        }
    }
}
