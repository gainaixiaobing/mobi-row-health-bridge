import Foundation
import CoreBluetooth
import SwiftUI
import MobiRowerCore

enum RowerConnectionState: Equatable {
    case disconnected
    case scanning
    case connecting
    case connected
    case reconnecting
}

struct DiscoveredRower: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
}

/// Main-actor-ish app model: owns Bluetooth, the recorder and the local store.
/// All CoreBluetooth callbacks are delivered on the main queue.
final class RowerModel: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let ftmsService = CBUUID(string: "1826")
    private static let batteryService = CBUUID(string: "180F")
    private static let rowerDataCharacteristic = CBUUID(string: "2AD1")
    private static let rowerStatusCharacteristic = CBUUID(string: "2AD3")
    private static let machineStatusCharacteristic = CBUUID(string: "2ADA")
    private static let batteryLevelCharacteristic = CBUUID(string: "2A19")
    private static let mobiPrivateService = CBUUID(string: "8800")

    @Published private(set) var bluetoothState: CBManagerState = .unknown
    @Published private(set) var connection: RowerConnectionState = .disconnected
    @Published private(set) var discovered: [DiscoveredRower] = []
    @Published private(set) var connectedName: String?
    @Published private(set) var connectingName: String?
    @Published private(set) var batteryPercent: Int?
    @Published private(set) var connectedSince: Date?

    @Published private(set) var latestSample: RowerSample?
    @Published private(set) var activeSession: RowingSession?
    @Published private(set) var sessions: [RowingSession] = []

    /// Diagnostics for the Gate 2 “连续 30 分钟不丢帧” acceptance run.
    @Published private(set) var framesReceived = 0
    @Published private(set) var framesRejected = 0
    @Published private(set) var maxFrameGap: TimeInterval = 0
    @Published private(set) var gapsOver2_5s = 0

    @Published var notice: String?

    private let store: SessionStore
    private let recorder: RowingRecorder
    let health = HealthKitWriter()
    private var central: CBCentralManager!

    private var peripheral: CBPeripheral?
    private var reconnectID: UUID?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var lastFrameTime: Date?

    private var wantsScan = false
    private var wantsReconnect = false
    private var hasRequestedInitialScan = false
    private var reconnectWork: DispatchWorkItem?
    private var scanTimeoutWork: DispatchWorkItem?
    private var connectTimeoutWork: DispatchWorkItem?
    private var sawRowerDataCharacteristic = false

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
        self.central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Scanning and connecting

    /// Called once when the live screen first appears; safe to call repeatedly.
    func startInitialScanIfNeeded() {
        guard !hasRequestedInitialScan else { return }
        hasRequestedInitialScan = true
        startScanning()
    }

    func startScanning() {
        guard connection != .connected else { return }
        cancelPendingConnection()
        wantsScan = true
        wantsReconnect = false
        notice = nil
        if bluetoothState == .poweredOn { beginScanning() }
    }

    /// Cancels a pending connect (or reconnect) before a rescan. Without this a
    /// `central.connect` call can stay pending forever and silently grab the old
    /// peripheral again after the user asked to scan.
    private func cancelPendingConnection() {
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        if connection == .connecting || connection == .reconnecting {
            if let p = peripheral { central.cancelPeripheralConnection(p) }
        }
        peripheral = nil
        reconnectID = nil
        connectingName = nil
        connection = .disconnected
        central.stopScan()
    }

    func stopScanning() {
        wantsScan = false
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        central.stopScan()
        if connection == .scanning { connection = .disconnected }
    }

    private func beginScanning() {
        guard bluetoothState == .poweredOn, connection != .connected, connection != .connecting else { return }
        central.stopScan()
        discovered = []
        discoveredPeripherals.removeAll()
        sawRowerDataCharacteristic = false
        connection = .scanning
        central.scanForPeripherals(
            withServices: [Self.ftmsService],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        scheduleScanTimeout()
    }

    private func scheduleScanTimeout() {
        scanTimeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.connection == .scanning else { return }
            self.central.stopScan()
            self.wantsScan = false
            self.connection = .disconnected
            self.notice = "还没发现划船机。先拉 3–5 下把手把它唤醒，再点「重新扫描」。"
        }
        scanTimeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    func connect(to device: DiscoveredRower) {
        guard let target = discoveredPeripherals[device.id] else {
            notice = "这个设备已经不在列表里，请重新扫描。"
            return
        }
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        central.stopScan()
        wantsScan = false
        wantsReconnect = false
        peripheral = target
        reconnectID = device.id
        connectingName = device.name
        target.delegate = self
        connection = .connecting
        notice = nil
        central.connect(target, options: nil)

        // A central.connect call has no built-in timeout. If the peripheral is
        // asleep or out of range, do not leave the UI in .connecting forever.
        connectTimeoutWork?.cancel()
        let targetID = target.identifier
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.connection == .connecting,
                  self.peripheral?.identifier == targetID else { return }
            if let p = self.peripheral { self.central.cancelPeripheralConnection(p) }
            self.peripheral = nil
            self.reconnectID = nil
            self.connectingName = nil
            self.connection = .disconnected
            self.notice = "连接超时。拉一下把手唤醒划船机，再点「扫描划船机」。"
        }
        connectTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
    }

    private func scheduleReconnect(after seconds: TimeInterval = 1.5) {
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.beginReconnect() }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func beginReconnect() {
        guard bluetoothState == .poweredOn, wantsReconnect, let target = peripheral else { return }
        connection = .reconnecting
        // The machine stops advertising for ~20 s when idle. Keep a pending connect
        // and scan so a pull of the handle wakes it and the same session can continue.
        central.connect(target, options: nil)
        central.scanForPeripherals(
            withServices: [Self.ftmsService],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    // MARK: - CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothState = central.state
        switch central.state {
        case .poweredOn:
            if wantsReconnect {
                scheduleReconnect(after: 0.3)
            } else if wantsScan {
                beginScanning()
            }
        case .unauthorized:
            connection = .disconnected
            notice = "没有蓝牙权限。请到系统设置中允许本 App 使用蓝牙。"
        case .poweredOff:
            connection = .disconnected
            notice = "蓝牙已关闭。请先在控制中心或系统设置中打开蓝牙。"
        case .unsupported:
            connection = .disconnected
            notice = "这台设备不支持低功耗蓝牙。"
        default:
            break
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier

        if wantsReconnect, id == reconnectID {
            central.stopScan()
            connection = .connecting
            central.connect(peripheral, options: nil)
            return
        }

        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = peripheral.name ?? advName ?? "FTMS 划船机"
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let looksLikeRower = name.uppercased().hasPrefix("MB-MRH")
            || name.contains("莫比")
            || services.contains(Self.ftmsService)
            || services.contains(Self.mobiPrivateService)
        guard looksLikeRower else { return }

        discoveredPeripherals[id] = peripheral
        if let index = discovered.firstIndex(where: { $0.id == id }) {
            discovered[index].name = name
            discovered[index].rssi = RSSI.intValue
        } else {
            discovered.append(DiscoveredRower(id: id, name: name, rssi: RSSI.intValue))
        }
        discovered.sort { $0.rssi > $1.rssi }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        central.stopScan()
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        connection = .connected
        wantsReconnect = false
        wantsScan = false
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        connectedSince = Date()
        connectingName = nil
        connectedName = peripheral.name ?? "小莫划船机"
        batteryPercent = nil
        sawRowerDataCharacteristic = false
        lastFrameTime = nil
        recorder.deviceName = connectedName ?? "小莫划船机"
        recorder.reconnected()
        activeSession = recorder.activeSession
        notice = nil
        peripheral.delegate = self
        peripheral.discoverServices([Self.ftmsService, Self.batteryService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        connection = .reconnecting
        wantsReconnect = true
        notice = "连接没有成功，正在重试。拉一下把手让器械广播。"
        scheduleReconnect()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        connection = .reconnecting
        wantsReconnect = true
        connectedSince = nil
        connectedName = nil
        connectingName = nil
        batteryPercent = nil
        lastFrameTime = nil
        recorder.disconnected()
        activeSession = recorder.activeSession
        scheduleReconnect()
    }

    // MARK: - CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            notice = "发现服务失败：\(error.localizedDescription)"
            return
        }
        let services = peripheral.services ?? []
        let hasFTMS = services.contains { $0.uuid == Self.ftmsService }
        if !hasFTMS {
            notice = "已连接，但没有找到 FTMS 服务（1826）。请重新扫描并确认选的是小莫划船机。"
        }
        for service in services where service.uuid == Self.ftmsService || service.uuid == Self.batteryService {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            notice = "发现特征失败：\(error.localizedDescription)"
            return
        }
        for characteristic in service.characteristics ?? [] {
            let uuid = characteristic.uuid
            if uuid == Self.rowerDataCharacteristic {
                sawRowerDataCharacteristic = true
                peripheral.setNotifyValue(true, for: characteristic)
            } else if uuid == Self.rowerStatusCharacteristic || uuid == Self.machineStatusCharacteristic {
                // Read-only status notifications are allowed; they are not a movement source.
                peripheral.setNotifyValue(true, for: characteristic)
            } else if uuid == Self.batteryLevelCharacteristic {
                peripheral.readValue(for: characteristic)
                if characteristic.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error, characteristic.uuid == Self.rowerDataCharacteristic {
            notice = "订阅 2AD1 失败：\(error.localizedDescription)"
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            notice = "读取数据出错：\(error.localizedDescription)"
            return
        }
        guard let data = characteristic.value else { return }
        let uuid = characteristic.uuid
        if uuid == Self.rowerDataCharacteristic {
            handleRowerData(data)
        } else if uuid == Self.batteryLevelCharacteristic {
            batteryPercent = Int(data.first ?? 0)
        }
    }

    // MARK: - Sample handling

    private func handleRowerData(_ data: Data) {
        let now = Date()
        framesReceived += 1
        if let lastFrameTime {
            let gap = now.timeIntervalSince(lastFrameTime)
            maxFrameGap = max(maxFrameGap, gap)
            if gap > 2.5 { gapsOver2_5s += 1 }
        }
        lastFrameTime = now

        guard let sample = RowerFrame.decode(data) else {
            framesRejected += 1
            return
        }
        latestSample = sample

        do {
            let outcome = try recorder.ingest(sample, at: now)
            switch outcome {
            case .started:
                syncActiveSession()
                refreshSessions()
            case .restarted:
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
            if let ended {
                // Auto-export only when permission was granted before; never prompts here.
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
