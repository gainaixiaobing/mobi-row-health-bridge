import Foundation
import CoreBluetooth
import SwiftUI
import Combine
import MobiRowerCore

/// iOS app model: composes the shared BLE client, the session recorder, the local
/// store and the HealthKit writer. CoreBluetooth now lives in RowerBLEClient
/// (MobiRowerCore) so the watchOS target can use the same code.
final class RowerModel: NSObject, ObservableObject {
    let ble = RowerBLEClient()
    private let store: SessionStore
    private let recorder: RowingRecorder
    let health = HealthKitWriter()

    private var cancellables = Set<AnyCancellable>()
    private var hasRequestedInitialScan = false
    private var lastBLEState: RowerConnectionState = .disconnected
    /// Serialises one Health export per session on the main actor; paired with
    /// the ExternalUUID lookup in HealthKitWriter this prevents duplicate workouts.
    private var healthExportsInFlight = Set<UUID>()

    @Published private(set) var latestSample: RowerSample?
    @Published private(set) var activeSession: RowingSession?
    @Published private(set) var sessions: [RowingSession] = []

    // MARK: - BLE state (computed from the shared client)

    var bluetoothState: CBManagerState { ble.bluetoothState }
    var connection: RowerConnectionState { ble.connection }
    var discovered: [DiscoveredRower] { ble.discovered }
    var connectedName: String? { ble.connectedName }
    var connectingName: String? { ble.connectingName }
    var batteryPercent: Int? { ble.batteryPercent }
    var connectedSince: Date? { ble.connectedSince }
    var framesReceived: Int { ble.diagnostics.framesReceived }
    var framesRejected: Int { ble.diagnostics.framesRejected }
    var maxFrameGap: TimeInterval { ble.diagnostics.maxFrameGap }
    var gapsOver2_5s: Int { ble.diagnostics.gapsOver2_5s }

    var notice: String? {
        get { ble.notice }
        set { ble.notice = newValue }
    }

    override init() {
        let store: SessionStore
        let recorder: RowingRecorder
        do {
            let url = try SessionStore.defaultURL()
            let created = try SessionStore(url: url)
            // A session left open by a previous process is closed at its last sample time.
            try created.closeUnfinishedSessions()
            store = created
            recorder = RowingRecorder(store: created)
        } catch {
            fatalError("无法打开本地数据库：\(error.localizedDescription)")
        }
        self.store = store
        self.recorder = recorder
        super.init()
        self.sessions = (try? store.allSessions()) ?? []

        ble.onSample = { [weak self] sample in self?.consume(sample) }
        ble.onState = { [weak self] state in self?.bleStateDidChange(state) }
        // Views observe RowerModel; forward changes from the composed BLE client.
        ble.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    // MARK: - BLE control (thin delegation)

    /// Called once when the live screen first appears; safe to call repeatedly.
    func startInitialScanIfNeeded() {
        guard !hasRequestedInitialScan else { return }
        hasRequestedInitialScan = true
        startScanning()
    }

    func startScanning() { ble.startScanning() }
    func stopScanning() { ble.stopScanning() }
    func connect(to device: DiscoveredRower) { ble.connect(to: device) }

    private func bleStateDidChange(_ state: RowerConnectionState) {
        let old = lastBLEState
        lastBLEState = state
        switch state {
        case .connected:
            if old != .connected {
                recorder.deviceName = ble.connectedName ?? "小莫划船机"
                recorder.reconnected()
                activeSession = recorder.activeSession
            }
        case .reconnecting:
            if old == .connected || old == .reconnecting {
                recorder.disconnected()
                activeSession = recorder.activeSession
            }
        case .disconnected:
            if old == .connected || old == .reconnecting {
                recorder.disconnected()
                activeSession = recorder.activeSession
            }
        default:
            break
        }
    }

    // MARK: - Sample handling

    private func consume(_ sample: RowerSample) {
        latestSample = sample
        do {
            let outcome = try recorder.ingest(sample, at: Date())
            switch outcome {
            case .started, .restarted:
                syncActiveSession()
                refreshSessions()
            case .appended:
                syncActiveSession()
            default:
                activeSession = recorder.activeSession
            }
        } catch {
            notice = "保存失败：\(error.localizedDescription)"
        }
    }

    private func syncActiveSession() {
        let session = recorder.activeSession
        activeSession = session
        guard let session else { return }
        if let index = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[index] = session
        } else {
            sessions.insert(session, at: 0)
        }
    }

    // MARK: - Session actions and queries

    func endSession() {
        do {
            let ended = try recorder.endSession()
            syncActiveSession()
            refreshSessions()
            // v1: phone no longer writes a workout by default. If the user opted in
            // (Settings > phone writes Health when no watch), reuse Gate 3's writer.
            if let ended, UserDefaults.standard.bool(forKey: AppSettings.phoneHealthExportKey) {
                Task { await exportToHealth(sessionID: ended.id, askPermission: false) }
            }
        } catch {
            notice = "结束会话失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Apple Health

    func healthExportDate(for sessionID: UUID) -> Date? {
        (try? store.healthExport(sessionID: sessionID))?.exportedAt
    }

    /// Writes one finished session to Apple Health. `askPermission` is true only
    /// from the explicit button; automatic export never triggers a system sheet.
    @MainActor
    func exportToHealth(sessionID: UUID, askPermission: Bool) async {
        guard let session = try? store.session(id: sessionID), session.endedAt != nil else { return }
        guard !healthExportsInFlight.contains(sessionID) else { return }
        healthExportsInFlight.insert(sessionID)
        defer { healthExportsInFlight.remove(sessionID) }

        guard health.isAvailable else {
            if askPermission { notice = "这台设备不支持健康数据。" }
            return
        }
        if (try? store.healthExport(sessionID: sessionID)) != nil { return }

        do {
            if askPermission {
                let granted = try await health.requestAuthorization()
                guard granted else {
                    notice = "没有获得写入「健康」的权限。"
                    return
                }
            } else if !health.isAuthorized {
                return
            }

            // Re-check after the authorization await; another path may have finished.
            if (try? store.healthExport(sessionID: sessionID)) != nil { return }

            let samples = (try? store.samples(for: sessionID)) ?? []
            guard let summary = RowingWorkout.summary(session: session, samples: samples) else { return }
            let workoutID = try await health.save(summary)
            try store.markHealthExported(sessionID: sessionID, workoutUUID: workoutID)
            notice = "已写入「健康」。"
            objectWillChange.send()
        } catch {
            notice = error.localizedDescription
        }
    }

    func startNewSession() {
        do {
            _ = try recorder.startNewSession()
            latestSample = nil
            syncActiveSession()
            refreshSessions()
        } catch {
            notice = "新建会话失败：\(error.localizedDescription)"
        }
    }

    func refreshSessions() {
        do {
            sessions = try store.allSessions()
            if let active = recorder.activeSession { activeSession = active } else { activeSession = nil }
        } catch {
            notice = "读取历史失败：\(error.localizedDescription)"
        }
    }

    func fetchSession(id: UUID) -> RowingSession? {
        try? store.session(id: id)
    }

    func samples(for sessionID: UUID) -> [StoredRowingSample] {
        (try? store.samples(for: sessionID)) ?? []
    }

    func deleteSession(id: UUID) {
        do {
            _ = try store.deleteSession(id: id)
            refreshSessions()
        } catch {
            notice = "删除失败：\(error.localizedDescription)"
        }
    }

    /// Writes a UTF-8 CSV into the temporary directory and returns its URL for ShareLink.
    func makeCSVFile(for session: RowingSession) -> URL? {
        let samples = self.samples(for: session.id)
        let csv = RowingCSV.export(session: session, samples: samples)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(RowingCSV.fileName(for: session))
        do {
            try csv.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            notice = "导出 CSV 失败：\(error.localizedDescription)"
            return nil
        }
    }

    func dismissNotice() { notice = nil }

    /// A readable phase label for the live header.
    var phaseLabel: String {
        if recorder.activeSession == nil {
            return connection == .connected ? "等待第一桨" : "未开始"
        }
        switch recorder.phase {
        case .rowing: return "划行中"
        case .resting: return "休息中"
        case .disconnected: return "已断开 · 等待重连"
        case .idle: return "等待第一桨"
        }
    }

    var isWaitingForResetAfterEnd: Bool { recorder.isWaitingForResetAfterEnd }
}