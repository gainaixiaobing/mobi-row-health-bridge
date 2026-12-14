import Foundation
@preconcurrency import CoreBluetooth
import Combine

public enum RowerConnectionState: Equatable, Sendable {
    case disconnected
    case scanning
    case connecting
    case connected
    case reconnecting
}

public struct DiscoveredRower: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var rssi: Int

    public init(id: UUID, name: String, rssi: Int) {
        self.id = id
        self.name = name
        self.rssi = rssi
    }
}

public struct RowerBLEDiagnostics: Equatable, Sendable {
    public var framesReceived = 0
    public var framesRejected = 0
    public var maxFrameGap: TimeInterval = 0
    public var gapsOver2_5s = 0

    public init() {}
}

/// Shared CoreBluetooth client for iOS and watchOS.
///
/// Platform-neutral: no SwiftUI and no SessionStore. It scans, connects,
/// reconnects, subscribes to 2AD1 (read-only) and forwards decoded samples
/// through `onSample`. `onState` is called when the connection state changes.
/// All CoreBluetooth callbacks are delivered on the main queue.
public final class RowerBLEClient: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let ftmsService = CBUUID(string: "1826")
    private static let batteryService = CBUUID(string: "180F")
    private static let rowerDataCharacteristic = CBUUID(string: "2AD1")
    private static let rowerStatusCharacteristic = CBUUID(string: "2AD3")
    private static let machineStatusCharacteristic = CBUUID(string: "2ADA")
    private static let batteryLevelCharacteristic = CBUUID(string: "2A19")
    private static let mobiPrivateService = CBUUID(string: "8800")

    @Published public private(set) var bluetoothState: CBManagerState = .unknown
    @Published public private(set) var connection: RowerConnectionState = .disconnected {
        didSet {
            if oldValue != connection { onState?(connection) }
        }
    }
    @Published public private(set) var discovered: [DiscoveredRower] = []
    @Published public private(set) var connectedName: String?
    @Published public private(set) var connectingName: String?
    @Published public private(set) var batteryPercent: Int?
    @Published public private(set) var connectedSince: Date?
    @Published public private(set) var latestSample: RowerSample?
    @Published public private(set) var diagnostics = RowerBLEDiagnostics()
    @Published public var notice: String?

    /// Decoded 2AD1 sample callback. Called after the client updates its diagnostics.
    public var onSample: ((RowerSample) -> Void)?
    /// Connection state callback. The initial state before a change is not replayed.
    public var onState: ((RowerConnectionState) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var reconnectID: UUID?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var lastFrameTime: Date?

    private var wantsScan = false
    private var wantsReconnect = false
    private var reconnectWork: DispatchWorkItem?
    private var scanTimeoutWork: DispatchWorkItem?
    private var connectTimeoutWork: DispatchWorkItem?
    private var manuallyDisconnected = false

    public override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Scanning and connecting

    public func startScanning() {
        guard connection != .connected else { return }
        manuallyDisconnected = false
        cancelPendingConnection()
        wantsScan = true
        wantsReconnect = false
        notice = nil
        if bluetoothState == .poweredOn { beginScanning() }
    }

    /// Cancels a pending connect/reconnect before a rescan. Without this a
    /// `central.connect` call can stay pending forever and grab the old device again.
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

    public func stopScanning() {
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

    public func connect(to device: DiscoveredRower) {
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
        manuallyDisconnected = false
        peripheral = target
        reconnectID = device.id
        connectingName = device.name
        target.delegate = self
        connection = .connecting
        notice = nil
        central.connect(target, options: nil)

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

    /// Explicitly drop the link, stop scanning / reconnecting and do not auto-reconnect.
    public func disconnect() {
        wantsScan = false
        wantsReconnect = false
        manuallyDisconnected = true
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        central.stopScan()
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        } else {
            connection = .disconnected
        }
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
        central.connect(target, options: nil)
        central.scanForPeripherals(
            withServices: [Self.ftmsService],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    // MARK: - CBCentralManagerDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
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

    public func centralManager(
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

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        central.stopScan()
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        wantsReconnect = false
        wantsScan = false
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        connectedSince = Date()
        connectingName = nil
        connectedName = peripheral.name ?? "小莫划船机"
        batteryPercent = nil
        lastFrameTime = nil
        notice = nil
        peripheral.delegate = self
        // Set the state after the name fields so onState sees the connected name.
        connection = .connected
        peripheral.discoverServices([Self.ftmsService, Self.batteryService])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        if manuallyDisconnected {
            manuallyDisconnected = false
            connection = .disconnected
            return
        }
        connection = .reconnecting
        wantsReconnect = true
        notice = "连接没有成功，正在重试。拉一下把手让器械广播。"
        scheduleReconnect()
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        connectTimeoutWork?.cancel()
        connectTimeoutWork = nil
        connectedSince = nil
        connectedName = nil
        connectingName = nil
        batteryPercent = nil
        lastFrameTime = nil
        if manuallyDisconnected {
            manuallyDisconnected = false
            connection = .disconnected
            return
        }
        connection = .reconnecting
        wantsReconnect = true
        scheduleReconnect()
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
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

    public func peripheral(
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
                peripheral.setNotifyValue(true, for: characteristic)
            } else if uuid == Self.rowerStatusCharacteristic || uuid == Self.machineStatusCharacteristic {
                peripheral.setNotifyValue(true, for: characteristic)
            } else if uuid == Self.batteryLevelCharacteristic {
                peripheral.readValue(for: characteristic)
                if characteristic.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            }
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error, characteristic.uuid == Self.rowerDataCharacteristic {
            notice = "订阅 2AD1 失败：\(error.localizedDescription)"
        }
    }

    public func peripheral(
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
        diagnostics.framesReceived += 1
        if let lastFrameTime {
            let gap = now.timeIntervalSince(lastFrameTime)
            diagnostics.maxFrameGap = max(diagnostics.maxFrameGap, gap)
            if gap > 2.5 { diagnostics.gapsOver2_5s += 1 }
        }
        lastFrameTime = now

        guard let sample = RowerFrame.decode(data) else {
            diagnostics.framesRejected += 1
            return
        }
        latestSample = sample
        onSample?(sample)
    }
}
