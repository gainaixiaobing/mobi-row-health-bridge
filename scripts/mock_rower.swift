#!/usr/bin/env swift
//
//  mock_rower.swift — 仅用于开发自测的伪 FTMS 划船机（不连接真实设备）
//
//  用法:
//    swift scripts/mock_rower.swift [--interval 1.0] [--name MB-MRH-SIM]
//
//  它广播标准 FTMS 服务 1826，并按 1 Hz 发送与实机同布局的 25 字节 2AD1 帧：
//  先零帧 → 约 24 秒划行 → 6 秒静止 → 再划… 用于在没有真机时走通
//  「扫描 → 连接 → 实时 → 历史 → CSV」整条链路。它不会写任何特征。
//  真机验收仍须用 MB-MRH-<DEVICE_SUFFIX> 连跑 30 分钟。
//

import Foundation
import CoreBluetooth

setvbuf(stdout, nil, _IONBF, 0)

let ftmsService = CBUUID(string: "1826")
let rowerDataUUID = CBUUID(string: "2AD1")
let rowerStatusUUID = CBUUID(string: "2AD3")
let machineStatusUUID = CBUUID(string: "2ADA")
let batteryServiceUUID = CBUUID(string: "180F")
let batteryLevelUUID = CBUUID(string: "2A19")

let arguments = CommandLine.arguments
var interval = 1.0
var deviceName = "MB-MRH-SIM"
var i = 1
while i < arguments.count {
    switch arguments[i] {
    case "--interval":
        if i + 1 < arguments.count, let value = Double(arguments[i + 1]), value > 0 { interval = value }
        i += 2
    case "--name":
        if i + 1 < arguments.count { deviceName = arguments[i + 1] }
        i += 2
    default:
        i += 1
    }
}

func appendLE(_ value: UInt16, to data: inout Data) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
}

func appendLE(_ value: Int16, to data: inout Data) {
    var v = value.littleEndian
    withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
}

func appendLE24(_ value: Int, to data: inout Data) {
    data.append(UInt8(value & 0xFF))
    data.append(UInt8((value >> 8) & 0xFF))
    data.append(UInt8((value >> 16) & 0xFF))
}

/// Builds the same 25-byte flag 0x0D7E layout as the real MB-MRH rower.
func make2AD1Frame(
    cadenceSpm: Double,
    strokes: Int,
    distanceM: Int,
    pace: UInt16,
    powerW: Int16,
    kcal: Int,
    durationS: Int
) -> Data {
    var data = Data([0x7E, 0x0D])
    data.append(UInt8(max(0, min(255, Int(cadenceSpm * 2)))))
    appendLE(UInt16(max(0, min(65535, strokes))), to: &data)
    data.append(30)                                  // average stroke rate (skipped by decoder)
    appendLE24(distanceM, to: &data)
    appendLE(pace, to: &data)
    appendLE(UInt16(max(0, powerW)), to: &data)     // average power (skipped)
    appendLE(powerW, to: &data)                      // instantaneous power
    appendLE(Int16(0), to: &data)                    // average resistance (skipped)
    appendLE(UInt16(max(0, min(65535, kcal))), to: &data)
    data.append(contentsOf: [0, 0, 0])               // kcal/hour + kcal/min (skipped)
    data.append(6)                                   // MET (skipped)
    appendLE(UInt16(max(0, min(65535, durationS))), to: &data)
    precondition(data.count == 25, "mock frame must be 25 bytes, got \(data.count)")
    return data
}

final class MockRower: NSObject, CBPeripheralManagerDelegate {
    private var manager: CBPeripheralManager!
    private var dataCharacteristic: CBMutableCharacteristic!
    private var batteryCharacteristic: CBMutableCharacteristic!
    private var ticker: Timer?
    private var tick = 0
    private var activeSeconds = 0
    private var distance = 0.0
    private var strokes = 0.0
    private var kcal = 0
    private var didStartAdvertising = false
    private var subscribers = 0

    override init() {
        super.init()
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        print("state=\(peripheral.state.rawValue)")
        guard peripheral.state == .poweredOn else { return }

        let service = CBMutableService(type: ftmsService, primary: true)
        dataCharacteristic = CBMutableCharacteristic(
            type: rowerDataUUID, properties: [.notify, .read], value: nil, permissions: [.readable]
        )
        let status = CBMutableCharacteristic(
            type: rowerStatusUUID, properties: [.notify, .read], value: nil, permissions: [.readable]
        )
        let machine = CBMutableCharacteristic(
            type: machineStatusUUID, properties: [.notify, .read], value: nil, permissions: [.readable]
        )
        service.characteristics = [dataCharacteristic, status, machine]

        let batteryService = CBMutableService(type: batteryServiceUUID, primary: true)
        batteryCharacteristic = CBMutableCharacteristic(
            type: batteryLevelUUID, properties: [.read], value: Data([36]), permissions: [.readable]
        )
        batteryService.characteristics = [batteryCharacteristic]

        manager.removeAllServices()
        manager.add(service)
        manager.add(batteryService)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error { print("didAdd \(service.uuid.uuidString) error: \(error.localizedDescription)") }
        else { print("didAdd \(service.uuid.uuidString) ok") }
        guard !didStartAdvertising else { return }
        didStartAdvertising = true
        let advertisement: [String: Any] = [
            CBAdvertisementDataLocalNameKey: deviceName,
            CBAdvertisementDataServiceUUIDsKey: [ftmsService],
        ]
        peripheral.startAdvertising(advertisement)
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error { print("advertising error: \(error.localizedDescription)") }
        else { print("advertising as \(deviceName) (interval \(interval)s) — Ctrl-C to stop") }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        if request.characteristic.uuid == batteryLevelUUID {
            if request.offset > 0 { peripheral.respond(to: request, withResult: .invalidOffset); return }
            request.value = Data([36])
            peripheral.respond(to: request, withResult: .success)
        } else if request.characteristic.uuid == rowerDataUUID {
            request.value = lastFrame
            peripheral.respond(to: request, withResult: .success)
        } else {
            peripheral.respond(to: request, withResult: .success)
        }
    }

    private var lastFrame = Data(repeating: 0, count: 25)

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == rowerDataUUID else { return }
        subscribers += 1
        print("central subscribed to 2AD1 (subscribers=\(subscribers)); starting 1 Hz mock data")
        tick = 0
        activeSeconds = 0
        distance = 0
        strokes = 0
        kcal = 0
        push(frame: make2AD1Frame(cadenceSpm: 0, strokes: 0, distanceM: 0, pace: 0, powerW: 0, kcal: 0, durationS: 0))
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in self?.advance() }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == rowerDataUUID else { return }
        subscribers = max(0, subscribers - 1)
        if subscribers == 0 { ticker?.invalidate(); ticker = nil; print("central unsubscribed; paused") }
    }

    private func push(frame: Data) {
        lastFrame = frame
        let ok = manager.updateValue(frame, for: dataCharacteristic, onSubscribedCentrals: nil)
        if !ok { print("updateValue returned false (queue full); frame dropped by mock") }
    }

    private func advance() {
        tick += 1
        // 24 s work then 6 s rest, repeating. Counters hold during rest just like the real device.
        let phase = tick % 30
        let resting = phase >= 24
        if resting {
            let zero = make2AD1Frame(cadenceSpm: 0, strokes: Int(strokes), distanceM: Int(distance),
                                     pace: 0, powerW: 0, kcal: kcal, durationS: activeSeconds)
            push(frame: zero)
            return
        }
        activeSeconds += 1
        let cadence = 26.0 + Double((tick % 7) - 3)             // 23–29 spm
        distance += 1.70
        strokes += cadence / 60.0
        if activeSeconds % 15 == 0 { kcal += 1 }
        let power = Int16(max(4, Int((cadence * 0.5).rounded())))
        let frame = make2AD1Frame(cadenceSpm: cadence, strokes: Int(strokes), distanceM: Int(distance),
                                  pace: 290, powerW: power, kcal: kcal, durationS: activeSeconds)
        push(frame: frame)
        if tick % 30 == 1 || tick % 30 == 24 { print("tick=\(tick) duration=\(activeSeconds)s distance=\(Int(distance))m") }
    }
}

print("mock rower starting (name=\(deviceName), interval=\(interval)s)")
let mock = MockRower()
withExtendedLifetime(mock) {
    RunLoop.main.run()
}
