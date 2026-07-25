//
//  ContentView.swift
//  zone2beeper
//
//  Created by Ye Zhong on 6/29/26.
//

import AVFoundation
import HealthKit
import SwiftUI

struct ContentView: View {
    @State private var workoutManager = WorkoutManager()

    var body: some View {
        VStack(spacing: 28) {
            Text("Zone Beeper")
                .font(.title)
                .fontWeight(.semibold)

            VStack(spacing: 8) {
                Text(workoutManager.currentBPMText)
                    .font(.system(size: 72, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("BPM")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            Text(workoutManager.statusText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                if workoutManager.isWorkoutRunning {
                    Task {
                        await workoutManager.endWorkout()
                    }
                } else {
                    Task {
                        await workoutManager.requestAuthorizationAndStartWorkout()
                    }
                }
            } label: {
                Label(
                    workoutManager.isWorkoutRunning ? "End Walk" : "Start Walk",
                    systemImage: workoutManager.isWorkoutRunning ? "stop.fill" : "figure.walk"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding()
    }
}

@MainActor
@Observable
final class WorkoutManager: NSObject {
    private let healthStore = HKHealthStore()
    private let speechSynthesizer = AVSpeechSynthesizer()
    private let lowBPMThreshold = 120.0
    private let highBPMThreshold = 140.0
    private let sustainedDuration: TimeInterval = 15
    private let outOfRangeAlertCooldown: TimeInterval = 60
    private let periodicAnnouncementInterval: TimeInterval = 120
    private let staleSampleLimit: TimeInterval = 30

    private var workoutSession: HKWorkoutSession?
    private var workoutBuilder: HKLiveWorkoutBuilder?
    private var belowThresholdStart: Date?
    private var aboveThresholdStart: Date?
    private var lastOutOfRangeAlertDate: Date?
    private var lastSpokenAlertDate: Date?
    private var shouldConfirmInRange = false

    var currentBPM: Double?
    var statusText = "Ready"
    var isWorkoutRunning = false

    override init() {
        super.init()
        speechSynthesizer.delegate = self
    }

    var currentBPMText: String {
        guard let currentBPM else {
            return "--"
        }

        return currentBPM.formatted(.number.precision(.fractionLength(0)))
    }

    func requestAuthorizationAndStartWorkout() async {
        guard HKHealthStore.isHealthDataAvailable() else {
            statusText = "Health data is not available on this device."
            return
        }

        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate) else {
            statusText = "Heart rate data is unavailable."
            return
        }

        let workoutType = HKObjectType.workoutType()
        let typesToRead: Set<HKObjectType> = [heartRateType, workoutType]
        let typesToShare: Set<HKSampleType> = [workoutType]

        do {
            try await healthStore.requestAuthorization(toShare: typesToShare, read: typesToRead)
            try startWorkout()
        } catch {
            statusText = "HealthKit error: \(error.localizedDescription)"
        }
    }

    private func startWorkout() throws {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .walking
        configuration.locationType = .outdoor

        let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(
            healthStore: healthStore,
            workoutConfiguration: configuration
        )

        session.delegate = self
        builder.delegate = self

        let startDate = Date()
        session.startActivity(with: startDate)

        Task {
            do {
                try await builder.beginCollection(at: startDate)
                await MainActor.run {
                    self.workoutSession = session
                    self.workoutBuilder = builder
                    self.isWorkoutRunning = true
                    self.lastSpokenAlertDate = startDate
                    self.statusText = "Walking workout running"
                }
            } catch {
                await MainActor.run {
                    self.statusText = "Could not start collection: \(error.localizedDescription)"
                }
            }
        }
    }

    func endWorkout() async {
        workoutSession?.end()

        do {
            _ = try await workoutBuilder?.finishWorkout()
            resetWorkoutState(status: "Workout saved")
        } catch {
            resetWorkoutState(status: "Workout ended: \(error.localizedDescription)")
        }
    }

    private func resetWorkoutState(status: String) {
        workoutSession = nil
        workoutBuilder = nil
        belowThresholdStart = nil
        aboveThresholdStart = nil
        lastOutOfRangeAlertDate = nil
        lastSpokenAlertDate = nil
        shouldConfirmInRange = false
        isWorkoutRunning = false
        statusText = status
    }

    private func updateHeartRate(from builder: HKLiveWorkoutBuilder) {
        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              let statistics = builder.statistics(for: heartRateType),
              let heartRate = statistics.mostRecentQuantity()?
                .doubleValue(for: HKUnit.count().unitDivided(by: .minute())) else {
            return
        }

        currentBPM = heartRate

        guard let sampleDate = statistics.mostRecentQuantityDateInterval()?.end else {
            return
        }

        evaluateHeartRate(heartRate, sampleDate: sampleDate, at: Date())
    }

    private func evaluateHeartRate(_ bpm: Double, sampleDate: Date, at date: Date) {
        guard isFreshSample(from: sampleDate, at: date) else {
            return
        }

        if bpm < lowBPMThreshold {
            aboveThresholdStart = nil
            belowThresholdStart = belowThresholdStart ?? date

            if hasStayedOutOfRange(since: belowThresholdStart, at: date),
               canRepeatOutOfRangeAlert(at: date) {
                if speak("speed up, \(bpmText(for: bpm)) BPM", at: date) {
                    lastOutOfRangeAlertDate = date
                    shouldConfirmInRange = true
                }
            }
        } else if bpm > highBPMThreshold {
            belowThresholdStart = nil
            aboveThresholdStart = aboveThresholdStart ?? date

            if hasStayedOutOfRange(since: aboveThresholdStart, at: date),
               canRepeatOutOfRangeAlert(at: date) {
                if speak("slow down, \(bpmText(for: bpm)) BPM", at: date) {
                    lastOutOfRangeAlertDate = date
                    shouldConfirmInRange = true
                }
            }
        } else {
            belowThresholdStart = nil
            aboveThresholdStart = nil

            if shouldConfirmInRange, speak("in range, \(bpmText(for: bpm)) BPM", at: date) {
                shouldConfirmInRange = false
            } else if canMakePeriodicAnnouncement(at: date) {
                _ = speak("current heart rate, \(bpmText(for: bpm)) BPM", at: date)
            }
        }
    }

    private func isFreshSample(from sampleDate: Date, at date: Date) -> Bool {
        date.timeIntervalSince(sampleDate) <= staleSampleLimit
    }

    private func hasStayedOutOfRange(since startDate: Date?, at date: Date) -> Bool {
        guard let startDate else {
            return false
        }

        return date.timeIntervalSince(startDate) >= sustainedDuration
    }

    private func canRepeatOutOfRangeAlert(at date: Date) -> Bool {
        guard let lastOutOfRangeAlertDate else {
            return true
        }

        return date.timeIntervalSince(lastOutOfRangeAlertDate) >= outOfRangeAlertCooldown
    }

    private func canMakePeriodicAnnouncement(at date: Date) -> Bool {
        guard let lastSpokenAlertDate else {
            return false
        }

        return date.timeIntervalSince(lastSpokenAlertDate) >= periodicAnnouncementInterval
    }

    private func bpmText(for bpm: Double) -> String {
        bpm.formatted(.number.precision(.fractionLength(0)))
    }

    private func speak(_ message: String, at date: Date) -> Bool {
        lastSpokenAlertDate = date
        statusText = message.capitalized

        do {
            try activateAlertAudioSession()
        } catch {
            statusText = "Audio alert error: \(error.localizedDescription)"
            return false
        }

        let utterance = AVSpeechUtterance(string: message)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        speechSynthesizer.speak(utterance)
        return true
    }

    private func activateAlertAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playback,
            mode: .voicePrompt,
            options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers]
        )
        try session.setActive(true)
    }

    private func deactivateAlertAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            statusText = "Audio reset error: \(error.localizedDescription)"
        }
    }
}

extension WorkoutManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            self.deactivateAlertAudioSession()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            self.deactivateAlertAudioSession()
        }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              collectedTypes.contains(heartRateType) else {
            return
        }

        Task { @MainActor in
            self.updateHeartRate(from: workoutBuilder)
        }
    }

    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        Task { @MainActor in
            self.isWorkoutRunning = toState == .running
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            self.resetWorkoutState(status: "Workout failed: \(error.localizedDescription)")
        }
    }
}

#Preview {
    ContentView()
}
