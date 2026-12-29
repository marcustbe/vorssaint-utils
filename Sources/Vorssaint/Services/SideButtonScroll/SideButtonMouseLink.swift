// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreBluetooth
import Foundation
import os

/// Hears a Logitech mouse's own messages over Logitech's Bluetooth service,
/// the channel Logi Options+ uses. The mouse's input device is no use here:
/// Karabiner-Elements opens it exclusively when it remaps a button.
///
/// It only listens unless its owner calls `send`. macOS shares one connection
/// between every app that listens.
final class SideButtonMouseLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private static let service = CBUUID(string: "00010000-0000-1000-8000-011F2000046D")
    private static let messages = CBUUID(string: "00010001-0000-1000-8000-011F2000046D")

    private let queue: DispatchQueue
    private let log: Logger
    private let onMessage: ([UInt8]) -> Void
    private let onLost: () -> Void
    private let accepts: (String?) -> Bool
    private let onReady: () -> Void
    private var channels: [UUID: CBCharacteristic] = [:]
    private var central: CBCentralManager?
    private var mice: [UUID: CBPeripheral] = [:]
    private var cancelled = false

    /// Everything runs on `queue`, callbacks included.
    init(queue: DispatchQueue, log: Logger, onMessage: @escaping ([UInt8]) -> Void, onLost: @escaping () -> Void,
         accepts: @escaping (String?) -> Bool = { _ in true }, onReady: @escaping () -> Void = {}) {
        self.accepts = accepts
        self.onReady = onReady
        self.queue = queue
        self.log = log
        self.onMessage = onMessage
        self.onLost = onLost
        super.init()
        queue.async { [self] in
            guard !cancelled else { return }
            central = CBCentralManager(delegate: self, queue: queue,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
        }
    }

    /// Looks again for a mouse that connected after the last look.
    func refresh() {
        queue.async { [self] in findMice() }
    }

    /// Call on `queue`.
    func send(_ message: [UInt8]) {
        for (id, channel) in channels {
            guard let mouse = mice[id], mouse.state == .connected else { continue }
            mouse.writeValue(Data(message), for: channel, type: .withResponse)
        }
    }

    func cancel() {
        queue.async { [self] in
            cancelled = true
            for mouse in mice.values { central?.cancelPeripheralConnection(mouse) }
            mice = [:]
            channels = [:]
            central?.delegate = nil
            central = nil
        }
    }

    private func findMice() {
        guard let central, central.state == .poweredOn else { return }
        for mouse in central.retrieveConnectedPeripherals(withServices: [Self.service])
        where mice[mouse.identifier] == nil && accepts(mouse.name) {
            mice[mouse.identifier] = mouse
            mouse.delegate = self
            central.connect(mouse)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        log.notice("bluetooth state \(central.state.rawValue, privacy: .public)")
        guard central.state == .poweredOn else {
            mice = [:]
            channels = [:]
            onLost()
            return
        }
        findMice()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        mice[peripheral.identifier] = nil
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        channels[peripheral.identifier] = nil
        onLost()
        guard !cancelled, mice[peripheral.identifier] != nil else { return }
        // Waits, without scanning, until the mouse is back.
        central.connect(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] where service.uuid == Self.service {
            peripheral.discoverCharacteristics([Self.messages], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] where characteristic.uuid == Self.messages {
            peripheral.setNotifyValue(true, for: characteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        log.notice("listening to a mouse: \(characteristic.isNotifying, privacy: .public) \(error?.localizedDescription ?? "", privacy: .public)")
        guard characteristic.isNotifying, !cancelled else { return }
        channels[peripheral.identifier] = characteristic
        onReady()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        onMessage([UInt8](value))
    }
}
