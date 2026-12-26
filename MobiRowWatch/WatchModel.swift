import Foundation
import Combine
import HealthKit
import WatchKit
import MobiRowerCore

enum WatchScreen: Equatable {
    case standby
    case live
    case summary
}

struct WatchSummary: Equatable {
    let durationS: Int
    let distanceM: Int
    let activeEnergyKcal: Double
    let averageHeartRate: Int?
    let healthSaved: Bool
}

/// watchOS-side coordinator: shared BLE client + local recorder + one HKWorkoutSession.
final class WatchModel: NSObject, ObservableObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    let ble = RowerBLEClient()
    private let store: SessionStore
    private let recorder: RowingRecorder
    private let healthStore = HKHealthStore()
    private let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
    private let activeEnergyType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!

    private var bpmUnit: HKUnit { HKUnit.count().unitDivided(by: .minute()) }

    @Published private(set) var screen: WatchScreen = .standby
    @Published private(set) var heartRate: Int?
    @Published private(set) var activeEnergyKcal: Double = 0
    @Published private(set) var summary: WatchSummary?
    @Published private(set) var zeroStreak = 0
    @Published private(set) var isStartingWorkout = false
    @Published private(set) var isEndingWorkout = false
    @Published var showStopPrompt = false
    @Published var errorMessage: String?

    private var workoutSession: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var startedAt: Date?
    private var cancellables = Set<AnyCancellable>()
    private var didActivate = false
    private var autoConnectAttempted = false
    private var lastBLEState: RowerConnectionState = .disconnected
    private var lastDistanceSent: (value: Int, at: Date)?

    override init() {
        let store: SessionStore
        let recorder: RowingRecorder
        do {
            let url = try SessionStore.defaultURL()
            let created = try SessionStore(url: url)
            try created.closeUnfinishedSessions()
            store = created
            recorder = RowingRecorder(store: created)
        } catch {
            fatalError("无法打开本机数据库：\(error.localizedDescription)")
        }
        self.store = store
        self.recorder = recorder
        super.init()

        ble.onSample = { [weak self] sample in self?.consume(sample) }
        ble.onState = { [weak self] state in self?.bleStateDidChange(state) }
        ble.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // watch: one rower, so connect to the first discovered candidate automatically.
        ble.$discovered
            .sink { [weak self] devices in
                guard let self, self.ble.connection == .scanning,
                      !self.autoConnectAttempted, let first = devices.first else { return }
                self.autoConnectAttempted = true
                self.ble.connect(to: first)
            }
            .store(in: &cancellables)
    }

    // MARK: - Connection state forwarding

    /// Forwards BLE disconnects / reconnects into the recorder so the watch
    /// gets the same replay filtering and rest handling as the iPhone app.
    private func bleStateDidChange(_ state: RowerConnectionState) {
        let old = lastBLEState
        lastBLEState = state
        if state == .scanning { autoConnectAttempted = false }
        if state == .connected, old != .connected {
            recorder.deviceName = ble.connectedName ?? "小莫划船机"
        }
        recorder.applyConnectionTransition(from: old, to: state)
    }

    // MARK: - Lifecycle / scanning

    func activate() {
        guard !didActivate else { return }
        didActivate = true
        ble.startScanning()
    }

    func rescan() {
        autoConnectAttempted = false
        ble.startScanning()
    }

    // MARK: - Live display helpers

    /// Session delta from the attach baseline (kept at the session maximum when
    /// zero frames arrive after a device counter reset).
    var liveDurationS: Int {
        guard let session = recorder.activeSession else { return ble.latestSample?.durationS ?? 0 }
        return max(session.durationS, session.durationDelta(forCumulative: ble.latestSample?.durationS ?? 0))
    }

    var liveDistanceM: Int {
        guard let session = recorder.activeSession else { return ble.latestSample?.distanceM ?? 0 }
        return max(session.distanceM, session.distanceDelta(forCumulative: ble.latestSample?.distanceM ?? 0))
    }

    // MARK: - Samples / local recording

    private func consume(_ sample: RowerSample) {
        guard screen != .summary, !isEndingWorkout else { return }
        let now = Date()
        do {
            let outcome = try recorder.ingest(sample, at: now)
            switch outcome {
            case .started:
                if screen == .standby { enterLive() }
                Task { await beginHealthWorkoutIfNeeded() }
            case .restarted:
                zeroStreak = 0
                Task { await beginHealthWorkoutIfNeeded() }
            case .appended:
                if screen == .standby { enterLive() }
            default:
                break
            }
        } catch {
            errorMessage = "本地保存失败：\(error.localizedDescription)"
            return
        }

        if screen == .live, recorder.activeSession != nil {
            updateZeroStreak(sample)
            sendDistanceIfDue(sample, at: now)
        }
    }

    private func enterLive() {
        screen = .live
        zeroStreak = 0
        showStopPrompt = false
        heartRate = nil
        activeEnergyKcal = 0
        startedAt = Date()
        lastDistanceSent = nil
        errorMessage = nil
    }

    /// Manual start from the standby screen. The same path is used after the first
    /// moving sample auto-starts the local session.
    func startWorkoutFromButton() {
        guard screen == .standby else { return }
        guard ble.connection == .connected else {
            errorMessage = "先连接划船机（等它出现在附近）。"
            return
        }
        if recorder.activeSession == nil {
            do { _ = try recorder.startNewSession(at: Date()) } catch {
                errorMessage = "开始记录失败：\(error.localizedDescription)"
                return
            }
        }
        enterLive()
        Task { await beginHealthWorkoutIfNeeded() }
    }

    private func updateZeroStreak(_ sample: RowerSample) {
        if sample.isMoving {
            zeroStreak = 0
            return
        }
        zeroStreak += 1
        if zeroStreak == 150, !showStopPrompt {
            WKInterfaceDevice.current().play(.notification)
            showStopPrompt = true
        }
    }

    func cancelStopPrompt() {
        showStopPrompt = false
        zeroStreak = 0
    }

    // MARK: - HealthKit workout session

    private func requestHealthAuthorization() async throws {
        var share = Set<HKSampleType>([HKObjectType.workoutType(), heartRateType, activeEnergyType])
        if #available(watchOS 11.0, *),
           let distanceType = HKQuantityType.quantityType(forIdentifier: .distanceRowing) {
            share.insert(distanceType)
        }
        let read = Set<HKObjectType>([heartRateType])
        try await healthStore.requestAuthorization(toShare: share, read: read)
        guard healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
            throw NSError(domain: "MobiRowWatch", code: 3, userInfo: [NSLocalizedDescriptionKey: "未获得写入「健康」的权限。请到 iPhone 的「健康 → 共享 → 小莫划船机」打开授权。"])
        }
    }

    private func beginHealthWorkoutIfNeeded() async {
        guard workoutSession == nil, !isStartingWorkout else { return }
        guard HKHealthStore.isHealthDataAvailable() else {
            errorMessage = "这台手表不支持健康数据。"
            return
        }
        isStartingWorkout = true
        defer { isStartingWorkout = false }
        do {
            try await requestHealthAuthorization()
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .rowing
            configuration.locationType = .indoor
            let session = try HKWorkoutSession(healthStore: healthStore, configuration: configuration)
            let liveBuilder = session.associatedWorkoutBuilder()
            let dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: configuration)
            dataSource.enableCollection(for: heartRateType, predicate: nil)
            dataSource.enableCollection(for: activeEnergyType, predicate: nil)
            if #available(watchOS 11.0, *),
               let distanceType = HKQuantityType.quantityType(forIdentifier: .distanceRowing) {
                dataSource.disableCollection(for: distanceType)
            }
            liveBuilder.dataSource = dataSource
            liveBuilder.delegate = self
            session.delegate = self
            workoutSession = session
            builder = liveBuilder
            let start = Date()
            if startedAt == nil { startedAt = start }
            session.startActivity(with: start)
            try await liveBuilder.beginCollection(at: start)
        } catch {
            errorMessage = "健康训练未开始：\(error.localizedDescription)"
            workoutSession = nil
            builder = nil
        }
    }

    /// Writes a delta rowing distance every 10 s (watchOS 11+ only).
    private func sendDistanceIfDue(_ sample: RowerSample, at now: Date) {
        guard #available(watchOS 11.0, *), let builder else { return }
        guard let type = HKQuantityType.quantityType(forIdentifier: .distanceRowing) else { return }
        if let last = lastDistanceSent {
            guard now.timeIntervalSince(last.at) >= 10 else { return }
            let delta = max(0, sample.distanceM - last.value)
            if delta > 0 {
                let qty = HKQuantity(unit: .meter(), doubleValue: Double(delta))
                let qs = HKQuantitySample(type: type, quantity: qty, start: last.at, end: now)
                Task { try? await builder.addSamples([qs]) }
            }
            lastDistanceSent = (sample.distanceM, now)
        } else {
            lastDistanceSent = (sample.distanceM, now)
        }
    }

    // MARK: - Ending

    func endWorkout() async {
        guard screen == .live, !isEndingWorkout else { return }
        isEndingWorkout = true
        showStopPrompt = false
        let endDate = Date()
        let previousSession = recorder.activeSession
        let currentBuilder = builder
        let currentSession = workoutSession

        do { _ = try recorder.endSession(at: endDate) } catch {
            errorMessage = "结束本地会话失败：\(error.localizedDescription)"
        }
        var healthSaved = false
        currentSession?.end()
        if let currentBuilder {
            do {
                try await currentBuilder.endCollection(at: endDate)
                if let finishedWorkout = try await currentBuilder.finishWorkout() {
                    healthSaved = finishedWorkout.duration > 0
                }
            } catch {
                errorMessage = "健康训练保存失败：\(error.localizedDescription)"
            }
        }

        let average = currentBuilder?.statistics(for: heartRateType)?.averageQuantity()
            .flatMap { $0.doubleValue(for: bpmUnit) }
        summary = WatchSummary(
            durationS: previousSession?.durationS ?? Int(endDate.timeIntervalSince(startedAt ?? endDate)),
            distanceM: previousSession?.distanceM ?? 0,
            activeEnergyKcal: activeEnergyKcal,
            averageHeartRate: average.map { Int($0.rounded()) },
            healthSaved: healthSaved
        )
        workoutSession = nil
        builder = nil
        isEndingWorkout = false
        screen = .summary
    }

    func returnToStandby() {
        screen = .standby
        summary = nil
        zeroStreak = 0
        showStopPrompt = false
        heartRate = nil
        activeEnergyKcal = 0
        startedAt = nil
        lastDistanceSent = nil
        errorMessage = nil
        if ble.connection == .disconnected, ble.bluetoothState == .poweredOn { rescan() }
    }

    // MARK: - HKWorkoutSessionDelegate

    func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        if toState == .ended, self.workoutSession === workoutSession {
            DispatchQueue.main.async { [weak self] in
                self?.workoutSession = nil
            }
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.errorMessage = "健康训练出错：\(error.localizedDescription)"
        }
    }

    func workoutSession(_ workoutSession: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        // No extra event handling in M1.
    }

    // MARK: - HKLiveWorkoutBuilderDelegate

    func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        if collectedTypes.contains(heartRateType),
           let q = workoutBuilder.statistics(for: heartRateType)?.mostRecentQuantity() {
            let value = Int(q.doubleValue(for: bpmUnit).rounded())
            if value > 0 { DispatchQueue.main.async { [weak self] in self?.heartRate = value } }
        }
        if collectedTypes.contains(activeEnergyType),
           let q = workoutBuilder.statistics(for: activeEnergyType)?.sumQuantity() {
            let value = q.doubleValue(for: .kilocalorie())
            DispatchQueue.main.async { [weak self] in self?.activeEnergyKcal = value }
        }
    }

    func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {
        // No extra event handling in M1.
    }
}
