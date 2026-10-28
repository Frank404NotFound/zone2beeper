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
    @State private var showingRangeSettings = false
    @AppStorage("targetLowBPM") private var targetLowBPM = 120
    @AppStorage("targetHighBPM") private var targetHighBPM = 140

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
                        await workoutManager.requestAuthorizationAndStartWorkout(
                            low: Double(targetLowBPM), high: Double(targetHighBPM)
                        )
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
            .disabled(workoutManager.isTransitioning)

            Button("Target: \(targetLowBPM)–\(targetHighBPM) BPM") {
                showingRangeSettings = true
            }
            .disabled(workoutManager.isWorkoutRunning || workoutManager.isTransitioning)
        }
        .padding()
        .sheet(isPresented: $showingRangeSettings) {
            HeartRateRangeSettings()
        }
    }
}

@MainActor
@Observable
final class WorkoutManager: NSObject {
    private let healthStore = HKHealthStore()
    private let speechSynthesizer = AVSpeechSynthesizer()
    private let staleSampleLimit = HeartRateAlertEvaluator.staleSampleLimit
    private var lowBPMThreshold = 120.0
    private var highBPMThreshold = 140.0
    private var alertEvaluator: HeartRateAlertEvaluator?

    private enum Lifecycle {
        case idle, starting, running, ending
    }

    private var lifecycle: Lifecycle = .idle
    private var startAttemptID: UUID?
    private var workoutSession: HKWorkoutSession?
    private var workoutBuilder: HKLiveWorkoutBuilder?
    private var workoutStartDate: Date?
    private var workoutEndDate: Date?
    private var isFinishingWorkout = false
    private var lastSampleDate: Date?
    private var freshnessTask: Task<Void, Never>?

    var currentBPM: Double?
    var statusText = "Ready"
    var isWorkoutRunning: Bool { lifecycle == .running }
    var isTransitioning: Bool { lifecycle == .starting || lifecycle == .ending }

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

    func requestAuthorizationAndStartWorkout(low: Double, high: Double) async {
        guard lifecycle == .idle, low > 0, low < high else { return }
        let attemptID = UUID()
        startAttemptID = attemptID
        lowBPMThreshold = low
        highBPMThreshold = high
        lifecycle = .starting
        statusText = "Starting walk…"
        currentBPM = nil

        guard HKHealthStore.isHealthDataAvailable() else {
            resetWorkoutState(status: "Health data is not available on this device.")
            return
        }

        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate) else {
            resetWorkoutState(status: "Heart rate data is unavailable.")
            return
        }

        let workoutType = HKObjectType.workoutType()
        let typesToRead: Set<HKObjectType> = [heartRateType, workoutType]
        let typesToShare: Set<HKSampleType> = [workoutType]

        do {
            try await healthStore.requestAuthorization(toShare: typesToShare, read: typesToRead)
            guard lifecycle == .starting, startAttemptID == attemptID else { return }
            try await startWorkout()
        } catch {
            // A session failure delegate may already have handled cleanup.
            guard lifecycle == .starting, startAttemptID == attemptID else { return }
            workoutSession?.end()
            workoutBuilder?.discardWorkout()
            resetWorkoutState(status: "Could not start workout: \(error.localizedDescription)")
        }
    }

    private func startWorkout() async throws {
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
        workoutSession = session
        workoutBuilder = builder

        session.prepare()
        // Give the paired sensor time to connect before starting collection.
        try await Task.sleep(for: .seconds(3))
        guard lifecycle == .starting, workoutSession === session else { return }
        let startDate = Date()
        workoutStartDate = startDate
        session.startActivity(with: startDate)
        try await builder.beginCollection(at: startDate)
        guard lifecycle == .starting, workoutSession === session else { return }

        lifecycle = .running
        alertEvaluator = HeartRateAlertEvaluator(startedAt: startDate)
        statusText = "Waiting for heart rate…"
        startFreshnessMonitor()
        updateHeartRate(from: builder)
    }

    func endWorkout() async {
        guard lifecycle == .running,
              let session = workoutSession,
              workoutBuilder != nil else { return }
        lifecycle = .ending
        statusText = "Finishing walk…"
        freshnessTask?.cancel()
        freshnessTask = nil
        currentBPM = nil
        speechSynthesizer.stopSpeaking(at: .immediate)

        let endDate = Date()
        workoutEndDate = endDate
        session.stopActivity(with: endDate)
    }

    private func finishWorkout(session: HKWorkoutSession, builder: HKLiveWorkoutBuilder, endDate: Date) async {
        do {
            try await builder.endCollection(at: endDate)
            guard lifecycle == .ending, workoutSession === session else { return }
            _ = try await builder.finishWorkout()
            guard lifecycle == .ending, workoutSession === session else { return }
            session.end()
            resetWorkoutState(status: "Workout saved")
        } catch {
            guard lifecycle == .ending, workoutSession === session else { return }
            builder.discardWorkout()
            session.end()
            resetWorkoutState(status: "Could not save workout: \(error.localizedDescription)")
        }
    }

    private func resetWorkoutState(status: String) {
        freshnessTask?.cancel()
        freshnessTask = nil
        workoutSession = nil
        workoutBuilder = nil
        startAttemptID = nil
        workoutStartDate = nil
        workoutEndDate = nil
        isFinishingWorkout = false
        lastSampleDate = nil
        currentBPM = nil
        alertEvaluator = nil
        speechSynthesizer.stopSpeaking(at: .immediate)
        lifecycle = .idle
        statusText = status
    }

    private func startFreshnessMonitor() {
        freshnessTask?.cancel()
        freshnessTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.lifecycle == .running else { return }
                self.checkHeartRateFreshness(at: Date())
            }
        }
    }

    private func checkHeartRateFreshness(at date: Date) {
        if lastSampleDate == nil, let workoutStartDate,
           date.timeIntervalSince(workoutStartDate) > staleSampleLimit {
            statusText = "No heart rate. Check your sensor and Health access."
            return
        }
        guard let lastSampleDate, !isFreshSample(from: lastSampleDate, at: date) else { return }
        if currentBPM != nil {
            currentBPM = nil
            alertEvaluator?.invalidateSampleHistory()
            statusText = "Heart rate signal lost. Waiting for a fresh reading…"
        }
    }

    private func updateHeartRate(from builder: HKLiveWorkoutBuilder) {
        guard lifecycle == .running, workoutBuilder === builder,
              let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate),
              let statistics = builder.statistics(for: heartRateType),
              let heartRate = statistics.mostRecentQuantity()?
                .doubleValue(for: HKUnit.count().unitDivided(by: .minute())),
              let sampleDate = statistics.mostRecentQuantityDateInterval()?.end,
              let workoutStartDate else { return }

        let now = Date()
        guard heartRate.isFinite, heartRate > 0,
              sampleDate >= workoutStartDate,
              isFreshSample(from: sampleDate, at: now),
              lastSampleDate.map({ sampleDate > $0 }) ?? true else { return }

        if let lastSampleDate, now.timeIntervalSince(lastSampleDate) > staleSampleLimit {
            currentBPM = nil
            alertEvaluator?.invalidateSampleHistory()
        }
        if currentBPM == nil {
            statusText = "Walking workout running"
        }
        lastSampleDate = sampleDate
        currentBPM = heartRate
        evaluateHeartRate(heartRate, sampleDate: sampleDate, at: now)
    }

    private func evaluateHeartRate(_ bpm: Double, sampleDate: Date, at date: Date) {
        guard let alert = alertEvaluator?.evaluate(
            bpm: bpm, sampleDate: sampleDate, now: date,
            low: lowBPMThreshold, high: highBPMThreshold
        ) else { return }
        if speak(alert.message, at: date) {
            alertEvaluator?.recordSpoken(alert, at: date)
        }
    }

    private func isFreshSample(from sampleDate: Date, at date: Date) -> Bool {
        let age = date.timeIntervalSince(sampleDate)
        return age >= 0 && age <= staleSampleLimit
    }

    private func speak(_ message: String, at date: Date) -> Bool {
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
            guard !self.speechSynthesizer.isSpeaking else { return }
            self.deactivateAlertAudioSession()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            guard !self.speechSynthesizer.isSpeaking else { return }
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
            guard self.workoutSession === workoutSession else { return }
            if toState == .stopped, self.lifecycle == .starting {
                self.workoutBuilder?.discardWorkout()
                workoutSession.end()
                self.resetWorkoutState(status: "Workout stopped before it could start.")
            } else if toState == .stopped, self.lifecycle == .running || self.lifecycle == .ending,
                      !self.isFinishingWorkout, let builder = self.workoutBuilder {
                self.isFinishingWorkout = true
                self.lifecycle = .ending
                self.statusText = "Finishing walk…"
                self.freshnessTask?.cancel()
                self.freshnessTask = nil
                self.currentBPM = nil
                self.speechSynthesizer.stopSpeaking(at: .immediate)
                let endDate = self.workoutEndDate ?? date
                self.workoutEndDate = nil
                await self.finishWorkout(session: workoutSession, builder: builder, endDate: endDate)
            } else if toState == .ended, self.lifecycle != .idle {
                self.workoutBuilder?.discardWorkout()
                self.resetWorkoutState(status: "Workout ended unexpectedly.")
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.workoutSession === workoutSession else { return }
            self.workoutBuilder?.discardWorkout()
            workoutSession.end()
            self.speechSynthesizer.stopSpeaking(at: .immediate)
            self.resetWorkoutState(status: "Workout failed: \(error.localizedDescription)")
        }
    }
}

#Preview {
    ContentView()
}
