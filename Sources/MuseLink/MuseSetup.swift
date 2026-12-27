// Adapted from MuseDive for iPhone (Sources/Device/MuseBLEPeripheral.swift, commit 9f3711b), Copyright 2026 notef,
// which translates parts of the Muse Gadget SDK (linux/src/musegadget/ble_setup.py, commit 6a1630e),
// Copyright (c) Meta Platforms, Inc. and affiliates. Both under the Apache License, Version 2.0. See NOTICE.

import Foundation

/// The device's side of adding a gadget in the Muse app, without the Bluetooth that carries it.
/// The credentials it receives go to `MuseLink` and nowhere else.
@MainActor
public final class MuseSetup {
    public enum Ending: Equatable, Sendable { case paired(account: String), failed(String) }

    /// Packets for the Muse app, in order.
    public var onSend: (([Data]) -> Void)?
    public var onEnd: ((Ending) -> Void)?
    /// Whether an app nearby is waiting for the owner's tap. Anyone in range can connect, so the SDK token
    /// goes out, and credentials are taken, only after `approve()`.
    public var onWaiting: ((Bool) -> Void)?
    /// The most bytes that one packet can carry.
    public var packetLimit = 157

    private static let plaintextStatuses: Set<String> = [
        "error_encryption_required", "error_pairing_invalid_hello", "error_pairing_unavailable", "error_pairing_decrypt",
    ]
    private static let sensitive: Set<String> = [
        "provision", "provision_v2", "wifi_scan", "ota", "device.ota", "unpair", "set_wifi", "set_auth",
    ]

    private let session: MusePairingSession
    private let sdkToken: String
    private let verify: (MusePairingRecord) async -> Bool
    private let save: (MusePairingRecord) throws -> Void
    private let assembler = MuseBLEChunkAssembler()
    private var encryptedOnly = false
    private var approved = false
    private var waiting = false {
        didSet { if waiting != oldValue { onWaiting?(waiting) } }
    }
    private var checking: Task<Void, Never>?
    private var patience: Task<Void, Never>?
    private let approvalLimit: Duration

    public convenience init(link: MuseLink, sdkToken: String) {
        self.init(sdkToken: sdkToken, verify: { await link.accepts($0) }, save: { try link.adopt($0) })
    }

    /// The Muse app gives up on the owner's tap after 60 seconds.
    init(sdkToken: String, approvalLimit: Duration = .seconds(60), verify: @escaping (MusePairingRecord) async -> Bool,
         save: @escaping (MusePairingRecord) throws -> Void) {
        self.sdkToken = sdkToken
        self.approvalLimit = approvalLimit
        self.verify = verify
        self.save = save
        let bytes = (0..<3).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }
        let mac = "02:ad:70:" + bytes.joined(separator: ":")
        session = MusePairingSession(nodeId: "gadget-" + bytes.joined(), deviceId: "hatch-link:" + mac, mac: mac,
                                     firmwareVersion: MuseBLEAdvertisement.defaultFirmwareVersion, sdkToken: sdkToken,
                                     pairingPolicy: MusePairingSession.policyButton)
    }

    /// The owner's tap. It counts only for the app that is waiting now.
    public func approve() {
        guard waiting else { return }
        patience?.cancel()
        waiting = false
        approved = true
        send(status: "pairing_confirmed")
    }

    /// The Muse app went away. It has to begin again.
    public func dropped() {
        startOver()
        assembler.reset()
        session.reset()
        encryptedOnly = false
    }

    private func startOver() {
        checking?.cancel()
        checking = nil
        patience?.cancel()
        patience = nil
        approved = false
        waiting = false
    }

    public func receive(_ packet: Data) {
        guard let message = assembler.feed(packet) else { return }
        handle(message, decrypted: false)
    }

    private func handle(_ raw: Data, decrypted: Bool) {
        guard let command = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            send(status: "error_invalid_command")
            return
        }
        let action = command["action"] as? String ?? ""
        switch action {
        case "pairing_client_hello" where !decrypted: hello(command)
        case "pairing_encrypted" where !decrypted: open(command)
        case "get_device_info": send(session.deviceInfo())
        case _ where !decrypted:
            if !encryptedOnly, Self.sensitive.contains(action) { send(status: "error_encryption_required") }
        case "pairing_client_finished":
            guard session.handleClientFinished(command) else {
                startOver()
                send(status: "error_pairing_decrypt")
                return
            }
            send(status: "confirm_required")
            waiting = true
            patience = Task { [weak self, approvalLimit] in
                try? await Task.sleep(for: approvalLimit)
                if !Task.isCancelled { self?.expire() }
            }
        case _ where Self.sensitive.contains(action) && !(approved && session.isConfirmed):
            send(status: "error_pairing_confirm_required")
        case "wifi_scan":
            send(encrypted: ["type": "wifi_scan_result",
                             "networks": [["ssid": "Use current connection", "rssi": -40, "secure": false]]])
        case "provision_v2": provision(command)
        default: send(status: "error_unknown_action")
        }
    }

    private func expire() {
        guard waiting else { return }
        send(status: "pairing_confirm_timeout")
        dropped()
        onEnd?(.failed("Nobody tapped Approve within a minute. Start pairing again."))
    }

    private func hello(_ command: [String: Any]) {
        startOver()
        do {
            let ready = try session.handleHello(command)
            encryptedOnly = true
            send(ready)
        } catch MusePairingError.status(let status) {
            send(status: status)
        } catch { send(status: "error_pairing_invalid_hello") }
    }

    private func open(_ envelope: [String: Any]) {
        do {
            handle(Data(try session.decrypt(envelope).utf8), decrypted: true)
        } catch {
            startOver()
            send(status: "error_pairing_decrypt")
        }
    }

    private func provision(_ command: [String: Any]) {
        func text(_ key: String) -> String { command[key] as? String ?? "" }
        guard command["ssid"] is String, command["password"] is String, text("token_type") == "device",
              !text("access_token").isEmpty, !text("refresh_token").isEmpty else {
            send(status: "error_missing_credentials")
            return
        }
        guard MuseServerHosts.apiAllowed(text("api_url")), MuseServerHosts.apiAllowed(text("api_url_v2")),
              MuseServerHosts.noiseAllowed(text("noise_host")) else {
            send(status: "error_invalid_host")
            return
        }
        guard checking == nil else {
            send(status: "error_operation_in_progress")
            return
        }
        guard session.markProvisioning() else {
            send(status: "error_pairing_confirm_required")
            return
        }
        let record = MusePairingRecord(
            node_id: session.nodeId, access_token: text("access_token"), refresh_token: text("refresh_token"),
            username: text("username"), api_url: text("api_url"),
            api_url_v2: text("api_url_v2").isEmpty ? MuseBLEConstants.defaultAPIBase : text("api_url_v2"),
            noise_host: MuseServerHosts.noiseHost(text("noise_host")),
            preferred_vm_id: MuseVMSelector.sanitizePreferredVM(command["preferred_vm_id"]), sdk_token: sdkToken)
        // This phone is online already, so there is no Wi-Fi to join.
        send(status: "wifi_connecting")
        send(status: "wifi_connected")
        checking = Task { [weak self, verify] in
            let accepted = await verify(record)
            guard let self, !Task.isCancelled else { return }
            checking = nil
            finish(record, accepted: accepted)
        }
    }

    private func finish(_ record: MusePairingRecord, accepted: Bool) {
        guard accepted else {
            send(status: "auth_failed")
            onEnd?(.failed("Muse didn’t accept the new connection. Check that you’re online, then try again."))
            return
        }
        do {
            try save(record)
            send(status: "auth_ok")
            onEnd?(.paired(account: record.username))
        } catch {
            send(status: "error_storage")
            onEnd?(.failed(error.localizedDescription))
        }
    }

    // MARK: - Sending

    private func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let packets = try? MuseBLEFraming.encodeChunks(data, mtu: max(23, min(packetLimit, 160) + 3)) else { return }
        onSend?(packets)
    }

    private func send(encrypted object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let envelope = session.encryptJSON(String(decoding: data, as: UTF8.self)) else { return }
        send(envelope)
    }

    private func send(status: String) {
        if let envelope = session.encryptStatus(status) {
            send(envelope)
        } else if !encryptedOnly, Self.plaintextStatuses.contains(status) {
            onSend?([Data(status.utf8)])
        }
    }
}
