#!/usr/bin/env swift
//
//  probe.swift — 小莫划船机 BLE 探头（只读）
//
//  用法:
//    swift scripts/probe.swift list [秒数]           # 列出附近 BLE 设备，默认 20 秒
//    swift scripts/probe.swift connect <UUID>        # 按 macOS UUID 连接
//    swift scripts/probe.swift connect name:<片段>   # 按名称连接，如 name:小莫
//
//  只订阅 FFE4 通知，不向任何特征写入数据。
//

import Foundation
import CoreBluetooth

setvbuf(stdout, nil, _IONBF, 0)

let SERVICE_V1 = CBUUID(string: "FFE0")
let CHAR_WRITE = CBUUID(string: "FFE3")
let CHAR_NOTIFY = CBUUID(string: "FFE4")
let SERVICE_HRS = CBUUID(string: "180D")

func hexString(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

let NOTIFY_WHITELIST: Set<CBUUID> = [
    CBUUID(string: "FFE4"),
    CBUUID(string: "8811"), CBUUID(string: "8812"),
    CBUUID(string: "8813"), CBUUID(string: "8814"),
    CBUUID(string: "88E1"), CBUUID(string: "880E"),
    CBUUID(string: "2AD1"), CBUUID(string: "2AD3"), CBUUID(string: "2ADA"),
]

func describe(_ bytes: [UInt8]) -> String {
    if bytes.isEmpty { return "(空)" }
    let printable = bytes.allSatisfy { $0 >= 32 && $0 < 127 }
    if printable, let text = String(bytes: bytes, encoding: .ascii) {
        return "\"\(text)\""
    }
    if bytes.count <= 4 {
        var value: UInt32 = 0
        for (i, b) in bytes.enumerated() { value |= UInt32(b) << (8 * i) }
        return "uint=\(value)"
    }
    return ""
}

func propertyText(_ p: CBCharacteristicProperties) -> String {
    var out: [String] = []
    if p.contains(.read) { out.append("read") }
    if p.contains(.write) { out.append("write") }
    if p.contains(.writeWithoutResponse) { out.append("writeNR") }
    if p.contains(.notify) { out.append("notify") }
    if p.contains(.indicate) { out.append("indicate") }
    return out.isEmpty ? "-" : out.joined(separator: "|")
}

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let mode: String
    let argument: String?
    var central: CBCentralManager!
    var peripheral: CBPeripheral?
    var connected = false
    var frameCount = 0
    var started = Date()
    var reconnects = 0
    let maxReconnects = 30
    let sessionStart = Date()

    init(mode: String, argument: String?) {
        self.mode = mode
        self.argument = argument
        super.init()
        self.central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            print("蓝牙就绪。先拉 3–5 下划船机把手，让它从静默状态醒来。\n")
            central.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )

            if mode == "list" {
                let seconds = Double(argument ?? "") ?? 20
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                    central.stopScan()
                    print("\n扫描结束（\(Int(seconds)) 秒）。")
                    print("下一步：swift scripts/probe.swift connect <UUID>")
                    print("    或：swift scripts/probe.swift connect name:<名称片段>")
                    exit(0)
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                    if !self.connected && self.reconnects == 0 {
                        print("还没找到目标，继续扫描…（拉一下把手唤醒它）")
                    }
                }
            }

        case .unauthorized:
            print("没有蓝牙权限：系统设置 → 隐私与安全性 → 蓝牙，允许终端（或当前运行环境）后重跑。")
            exit(2)
        case .poweredOff:
            print("蓝牙已关闭，请先打开。")
            exit(2)
        default:
            print("蓝牙状态：\(central.state.rawValue)")
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = peripheral.name ?? advName ?? "—"
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let serviceText = services.map { $0.uuidString }.joined(separator: ",")
        let looksLikeTarget =
            services.contains(SERVICE_V1) ||
            name.contains("莫") ||
            name.lowercased().contains("mobi") ||
            name.lowercased().contains("xiaomo")

        if mode == "list" {
            if name == "—" && !looksLikeTarget { return }
            let flag = looksLikeTarget ? "  ← 疑似目标" : ""
            print("[\(name)] id=\(peripheral.identifier.uuidString) RSSI=\(RSSI.intValue) adv=[\(serviceText)]\(flag)")
            return
        }

        guard mode == "connect", let argument = argument else { return }

        let matched: Bool
        if argument.hasPrefix("name:") {
            matched = name.contains(String(argument.dropFirst(5)))
        } else {
            matched = peripheral.identifier.uuidString.caseInsensitiveCompare(argument) == .orderedSame
        }
        guard matched else { return }

        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        print("连接 \(name)（\(peripheral.identifier.uuidString)）…")
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connected = true
        print("已连接。发现服务…\n")
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        print("连接失败：\(error?.localizedDescription ?? "未知错误")")
        reconnectOrExit()
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        print("\n连接断开（\(error?.localizedDescription ?? "无错误")），共收到 \(frameCount) 帧。")
        reconnectOrExit()
    }

    func reconnectOrExit() {
        connected = false
        self.peripheral = nil
        let elapsed = Date().timeIntervalSince(sessionStart)
        guard reconnects < maxReconnects, elapsed < 300 else {
            print("结束：重连 \(reconnects) 次，共 \(frameCount) 帧，用时 \(Int(elapsed)) 秒。")
            exit(0)
        }
        reconnects += 1
        print("→ 1.5 秒后重连（第 \(reconnects) 次）… 拉一下把手让它重新广播")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.central.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            print("发现服务出错：\(error.localizedDescription)")
            return
        }
        for service in peripheral.services ?? [] {
            let mark = (service.uuid == SERVICE_V1 || service.uuid == SERVICE_HRS) ? "  ←" : ""
            print("服务 \(service.uuid.uuidString)\(mark)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error = error {
            print("发现特征出错：\(error.localizedDescription)")
            return
        }
        for ch in service.characteristics ?? [] {
            print("  特征 \(ch.uuid.uuidString)  [\(propertyText(ch.properties))]")
            if ch.properties.contains(.read) {
                peripheral.readValue(for: ch)
            }
            if NOTIFY_WHITELIST.contains(ch.uuid), ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                print("  → 订阅 \(ch.uuid.uuidString)")
                peripheral.setNotifyValue(true, for: ch)
                started = Date()
            }
        }
        print("")
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error = error {
            print("订阅失败：\(error.localizedDescription)")
        } else {
            print("订阅状态：\(characteristic.isNotifying ? "已开启" : "已关闭")\n")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let data = characteristic.value else { return }
        let bytes = [UInt8](data)
        frameCount += 1
        let elapsed = Date().timeIntervalSince(started)

        var note = ""
        if bytes.count >= 2 {
            let head = String(format: "%02X %02X", bytes[0], bytes[1])
            if head == "AB 03" { note = "  [旧水阻 / 磁阻路径]" }
            if head == "AB 04" { note = "  [通用划船机路径]" }
        }

        let kind = characteristic.isNotifying ? "通知" : "读"
        let prefix = String(format: "%7.1fs  [%@] %@  len=%2d  ", elapsed, kind, characteristic.uuid.uuidString, bytes.count)
        let extra = describe(bytes)
        print(prefix + hexString(bytes) + (extra.isEmpty ? "" : "  " + extra) + note)
    }
}

let args = Array(CommandLine.arguments.dropFirst())
guard let mode = args.first, ["list", "connect"].contains(mode) else {
    print("""
    用法:
      swift scripts/probe.swift list [秒数]           # 列出附近 BLE 设备，默认 20 秒
      swift scripts/probe.swift connect <UUID>        # 按 macOS UUID 连接
      swift scripts/probe.swift connect name:<片段>   # 按名称连接，如 name:小莫
    """)
    exit(1)
}

let probe = Probe(mode: mode, argument: args.count > 1 ? args[1] : nil)
RunLoop.main.run()