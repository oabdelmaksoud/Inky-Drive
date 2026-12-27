// Adapted from MuseDive for iPhone (Sources/Device/MuseBLEPeripheral.swift, commit 9f3711b), Copyright 2026 notef,
// Apache License, Version 2.0. See NOTICE.

@preconcurrency import CoreBluetooth
import Foundation
import MuseLink
import Observation

/// Shows this iPhone as a device that the Muse app can add over Bluetooth, only while the owner is pairing.
@MainActor @Observable
final class MuseBeacon: NSObject {
    enum Phase: Equatable { case off, starting, visible, connected, approval, paired(account: String), failed(String) }

    /// Short enough to fit in the advertisement beside the service's ID.
    static let name = "MG-ios"
    private static let service = CBUUID(string: "7fdd3d1c-38ea-46cf-8b46-314ecf5f240c")
    private static let input = CBUUID(string: "4d593029-28a2-4a6e-a1f0-3c2d5e8f9b01")
    private static let output = CBUUID(string: "d75dc4ca-7b2b-4e9c-8f0a-1d2e3f4a5b6c")
    private static let window = Duration.seconds(600)
    private static let packetGap = Duration.milliseconds(50)

    private(set) var phase = Phase.off
    /// Whether the Muse app has reached this iPhone at all since the start.
    private(set) var wasReached = false

    @ObservationIgnored private var manager: CBPeripheralManager?
    @ObservationIgnored private var channel: CBMutableCharacteristic?
    @ObservationIgnored private var app: CBCentral?
    @ObservationIgnored private var setup: MuseSetup?
    @ObservationIgnored private var queue: [Data] = []
    @ObservationIgnored private var lastSent = Data()
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?

    var running: Bool { [.starting, .visible, .connected, .approval].contains(phase) }

    func start(_ link: MuseLink, sdkToken: String) {
        stop()
        let setup = MuseSetup(link: link, sdkToken: sdkToken)
        setup.onSend = { [weak self] packets in
            self?.queue += packets
            self?.drain()
        }
        setup.onWaiting = { [weak self] waiting in
            guard let self, running else { return }
            phase = waiting ? .approval : app == nil ? .visible : .connected
        }
        setup.onEnd = { [weak self] in self?.ended($0) }
        self.setup = setup
        wasReached = false
        phase = .starting
        manager = CBPeripheralManager(delegate: self, queue: .main)
        close(after: Self.window, as: .failed("Pairing was open for 10 minutes and has closed. Try again."))
    }

    func stop() { shut(.off) }

    func approve() { setup?.approve() }

    private func ended(_ ending: MuseSetup.Ending) {
        // The Muse app still has to receive the last answer.
        switch ending {
        case .paired(let account):
            phase = .paired(account: account)
            close(after: .seconds(2), as: phase)
        case .failed(let reason): close(after: .seconds(2), as: .failed(reason))
        }
    }

    private func close(after delay: Duration, as last: Phase) {
        closing?.cancel()
        closing = Task { [weak self] in
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { self?.shut(last) }
        }
    }

    private func shut(_ last: Phase) {
        closing?.cancel()
        closing = nil
        setup?.dropped()
        setup = nil
        if let manager, manager.state == .poweredOn {
            manager.stopAdvertising()
            manager.removeAllServices()
        }
        manager?.delegate = nil
        manager = nil
        channel = nil
        forgetApp()
        phase = last
    }

    private func forgetApp() {
        app = nil
        queue = []
        lastSent = Data()
        pause?.cancel()
        pause = nil
    }

    /// One packet at a time: the Muse app loses packets that arrive closer together.
    private func drain() {
        guard pause == nil, let packet = queue.first, let manager, let channel, let app else { return }
        lastSent = packet
        // When this is refused, the system says when to try again.
        guard manager.updateValue(packet, for: channel, onSubscribedCentrals: [app]) else { return }
        queue.removeFirst()
        pause = Task { [weak self] in
            try? await Task.sleep(for: Self.packetGap)
            guard !Task.isCancelled, let self else { return }
            pause = nil
            drain()
        }
    }
}

extension MuseBeacon: @preconcurrency CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        switch peripheral.state {
        case .poweredOn:
            let input = CBMutableCharacteristic(type: Self.input, properties: [.write, .writeWithoutResponse],
                                                value: nil, permissions: [.writeable])
            let output = CBMutableCharacteristic(type: Self.output, properties: [.read, .notify],
                                                 value: nil, permissions: [.readable])
            channel = output
            let service = CBMutableService(type: Self.service, primary: true)
            service.characteristics = [input, output]
            peripheral.removeAllServices()
            peripheral.add(service)
        case .poweredOff: shut(.failed("Turn on Bluetooth, then try again."))
        case .unauthorized: shut(.failed("Allow Bluetooth for Inky in Settings, then try again."))
        case .unsupported: shut(.failed("This device can’t be added over Bluetooth."))
        default: break
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager else { return }
        if let error { shut(.failed(error.localizedDescription)); return }
        peripheral.startAdvertising([CBAdvertisementDataLocalNameKey: Self.name,
                                     CBAdvertisementDataServiceUUIDsKey: [Self.service]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager else { return }
        if let error { shut(.failed(error.localizedDescription)) } else if phase == .starting { phase = .visible }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard peripheral === manager, app == nil || app?.identifier == central.identifier else { return }
        app = central
        wasReached = true
        setup?.packetLimit = central.maximumUpdateValueLength
        phase = .connected
        drain()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard peripheral === manager, app?.identifier == central.identifier else { return }
        forgetApp()
        setup?.dropped()
        if running { phase = .visible }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard peripheral === manager else { return }
        guard request.characteristic.uuid == Self.output, app == nil || app?.identifier == request.central.identifier else {
            peripheral.respond(to: request, withResult: .readNotPermitted)
            return
        }
        guard request.offset <= lastSent.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = Data(lastSent.dropFirst(request.offset))
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard peripheral === manager, let first = requests.first else { return }
        var writes: [Data] = []
        for request in requests {
            guard request.central.identifier == app?.identifier, request.characteristic.uuid == Self.input else {
                peripheral.respond(to: first, withResult: .writeNotPermitted)
                return
            }
            let value = request.value ?? Data()
            if request.offset == 0 { writes.append(value) }
            else if let last = writes.last, request.offset == last.count { writes[writes.count - 1] = last + value }
            else {
                peripheral.respond(to: first, withResult: .invalidOffset)
                return
            }
        }
        peripheral.respond(to: first, withResult: .success)
        writes.forEach { setup?.receive($0) }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        if peripheral === manager { drain() }
    }
}
