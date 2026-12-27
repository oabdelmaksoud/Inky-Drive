import CryptoKit
import Foundation
import Testing
@testable import MuseLink

/// Plays the Muse app's side of adding a gadget.
@MainActor
private final class App {
    let setup: MuseSetup
    var saved: [MusePairingRecord] = []
    var endings: [MuseSetup.Ending] = []
    private(set) var plain: [String] = []
    private var objects: [[String: Any]] = []
    private let assembler = MuseBLEChunkAssembler()
    private let key = P256.KeyAgreement.PrivateKey()
    private let nonce = Data(repeating: 7, count: 16)
    private var keys: (mobileTx: Data, mobileRx: Data, sessionId: Data)?
    private var sent: UInt64 = 0

    init(accepts: Bool = true, refusesSaving: Bool = false, delay: Duration = .zero, approvalLimit: Duration = .seconds(60)) {
        final class Box { weak var app: App? }
        let box = Box()
        setup = MuseSetup(sdkToken: "mgst_test_token", approvalLimit: approvalLimit, verify: { _ in
            try? await Task.sleep(for: delay)
            return accepts
        }, save: { record in
            if refusesSaving { throw MuseCommandError("locked") }
            box.app?.saved.append(record)
        })
        box.app = self
        setup.onEnd = { [weak self] in self?.endings.append($0) }
        setup.onSend = { [weak self] in $0.forEach { self?.read($0) } }
    }

    private func read(_ packet: Data) {
        guard let message = assembler.feed(packet) else { return }
        if let object = try? JSONSerialization.jsonObject(with: message) as? [String: Any] { objects.append(object) }
        else { plain.append(String(decoding: message, as: UTF8.self)) }
    }

    func send(_ command: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: command)
        for packet in try MuseBLEFraming.encodeChunks(data, mtu: 100) { setup.receive(packet) }
    }

    func hello() throws {
        try send(["action": "pairing_client_hello", "version": 5, "pairing_auth": "none", "pairing_policy": "confirm_press",
                  "mobile_pub": MuseBase64URL.encode(key.publicKey.x963Representation),
                  "mobile_nonce": MuseBase64URL.encode(nonce)])
        let ready = try #require(objects.last)
        #expect(ready["type"] as? String == "pairing_ready")
        let device = try P256.KeyAgreement.PublicKey(x963Representation: MuseBase64URL.decode(ready["device_pub"]))
        let secret = try key.sharedSecretFromKeyAgreement(with: device).withUnsafeBytes { Data($0) }
        keys = MusePairingSession.deriveSessionKeys(
            ecdhSecret: secret, mobileNonce: nonce, deviceNonce: try MuseBase64URL.decode(ready["device_nonce"]),
            transcriptHash: try MuseBase64URL.decode(ready["transcript_hash"]))
        sent = 0
    }

    func sendSecret(_ command: [String: Any]) throws {
        let keys = try #require(keys)
        let id = MuseBase64URL.encode(keys.sessionId)
        let box = try AES.GCM.seal(
            JSONSerialization.data(withJSONObject: command), using: SymmetricKey(data: keys.mobileTx),
            nonce: AES.GCM.Nonce(data: MusePairingSession.recordNonce(direction: 0, counter: sent)),
            authenticating: MusePairingSession.recordAAD(sessionIdB64: id, direction: 0, counter: sent))
        try send(["action": "pairing_encrypted", "session_id": id, "counter": String(sent),
                  "ciphertext": MuseBase64URL.encode(box.ciphertext), "tag": MuseBase64URL.encode(box.tag)])
        sent += 1
    }

    /// Everything the device sent encrypted since the last hello.
    func answers() throws -> [[String: Any]] {
        let keys = try #require(keys)
        let id = MuseBase64URL.encode(keys.sessionId)
        return try objects.filter { $0["session_id"] as? String == id && $0["type"] as? String == "pairing_encrypted" }.map {
            let counter = try #require(UInt64($0["counter"] as? String ?? ""))
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: MusePairingSession.recordNonce(direction: 1, counter: counter)),
                ciphertext: MuseBase64URL.decode($0["ciphertext"], maxChars: 16384), tag: MuseBase64URL.decode($0["tag"]))
            let data = try AES.GCM.open(box, using: SymmetricKey(data: keys.mobileRx),
                                        authenticating: MusePairingSession.recordAAD(sessionIdB64: id, direction: 1, counter: counter))
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    func statuses() throws -> [String] { try answers().compactMap { $0["status"] as? String } }

    func finishHello() throws {
        try hello()
        try sendSecret(["action": "pairing_client_finished"])
    }

    func confirm() throws {
        try finishHello()
        setup.approve()
    }

    func provision(_ changes: [String: Any] = [:]) throws {
        try sendSecret(["action": "provision_v2", "ssid": "Use current connection", "password": "", "token_type": "device",
                        "access_token": "a", "refresh_token": "r", "username": "owner"].merging(changes) { $1 })
    }

    func waitForEnd() async throws {
        for _ in 0..<200 where endings.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    }
}

@MainActor
@Suite struct MuseSetupTests {
    @Test func addingTheDeviceInTheMuseAppSavesThePairing() async throws {
        let app = App()
        try app.confirm()
        let confirmed = try #require(try app.answers().last)
        #expect(confirmed["status"] as? String == "pairing_confirmed")
        #expect(confirmed["sdk_token"] as? String == "mgst_test_token")
        try app.sendSecret(["action": "wifi_scan"])
        #expect(try app.answers().last?["type"] as? String == "wifi_scan_result")
        try app.provision()
        try await app.waitForEnd()
        #expect(app.endings == [.paired(account: "owner")])
        #expect(app.saved.map(\.access_token) == ["a"])
        #expect(try app.statuses().suffix(3) == ["wifi_connecting", "wifi_connected", "auth_ok"])
    }

    @Test func credentialsMuseRefusesAreNotSaved() async throws {
        let app = App(accepts: false)
        try app.confirm()
        try app.provision()
        try await app.waitForEnd()
        #expect(app.saved.isEmpty)
        #expect(try app.statuses().last == "auth_failed")
        guard case .failed = app.endings.first else { Issue.record("expected a failure"); return }
    }

    @Test func aPairingThatCannotBeSavedIsReported() async throws {
        let app = App(refusesSaving: true)
        try app.confirm()
        try app.provision()
        try await app.waitForEnd()
        #expect(try app.statuses().last == "error_storage")
        #expect(app.saved.isEmpty && app.endings == [.failed("locked")])
    }

    @Test func credentialsAreRefusedBeforeTheAppConfirms() throws {
        let app = App()
        try app.send(["action": "provision_v2", "access_token": "a"])
        #expect(app.plain == ["error_encryption_required"])
        try app.hello()
        try app.provision()
        #expect(try app.statuses() == ["error_pairing_confirm_required"])
        #expect(app.saved.isEmpty)
    }

    @Test func nothingIsGivenOrTakenBeforeTheOwnerApproves() async throws {
        let app = App()
        var waiting: [Bool] = []
        app.setup.onWaiting = { waiting.append($0) }
        try app.finishHello()
        try app.provision()
        #expect(try app.statuses() == ["confirm_required", "error_pairing_confirm_required"])
        #expect(try app.answers().allSatisfy { $0["sdk_token"] == nil })
        #expect(app.saved.isEmpty && waiting == [true])
        app.setup.approve()
        #expect(try app.answers().last?["sdk_token"] as? String == "mgst_test_token")
        #expect(waiting == [true, false])
    }

    @Test func anApprovalNeverCarriesOverToAnotherApp() throws {
        let app = App()
        app.setup.approve()
        try app.confirm()
        try app.finishHello()
        try app.provision()
        #expect(try app.statuses() == ["confirm_required", "error_pairing_confirm_required"])
        app.setup.dropped()
        app.setup.approve()
        try app.finishHello()
        #expect(try app.statuses() == ["confirm_required"])
        #expect(app.saved.isEmpty)
    }

    @Test func anApprovalThatComesTooLateDoesNothing() async throws {
        let app = App(approvalLimit: .milliseconds(30))
        try app.finishHello()
        try await app.waitForEnd()
        app.setup.approve()
        #expect(try app.statuses() == ["confirm_required", "pairing_confirm_timeout"])
        #expect(try app.answers().allSatisfy { $0["sdk_token"] == nil })
        #expect(app.endings.count == 1 && app.saved.isEmpty)
    }

    @Test func anApprovalInTimeStopsTheClock() async throws {
        let app = App(approvalLimit: .milliseconds(30))
        try app.confirm()
        try await Task.sleep(for: .milliseconds(120))
        #expect(app.endings.isEmpty)
        try app.provision()
        try await app.waitForEnd()
        #expect(app.endings == [.paired(account: "owner")])
    }

    @Test func onlyAnotherAccountCountsAsAChange() throws {
        let credentials = MuseCredentials(service: "com.skymuse.tests." + UUID().uuidString)
        defer { credentials.delete() }
        let link = MuseLink(credentials: credentials, configuration: .ephemeral)
        func record(_ name: String) -> MusePairingRecord {
            MusePairingRecord(node_id: "n", access_token: "a", refresh_token: "r", username: name)
        }
        try link.adopt(record("owner"))
        let before = link.accountChanges
        let pairing = link.pairingGeneration
        try link.adopt(record("owner"))
        #expect(link.accountChanges == before)
        #expect(link.pairingGeneration == pairing + 1)
        try link.adopt(record("other"))
        #expect(link.accountChanges == before + 1)
        try link.adopt(record(""))
        #expect(link.accountChanges == before + 2)
    }

    @Test func anotherServerIsRefused() throws {
        let app = App()
        try app.confirm()
        try app.provision(["noise_host": "evil.example"])
        try app.provision(["api_url_v2": "https://evil.example"])
        #expect(try app.statuses().suffix(2) == ["error_invalid_host", "error_invalid_host"])
        #expect(app.saved.isEmpty)
    }

    @Test func aDroppedConnectionSavesNothingAndCanBeginAgain() async throws {
        let app = App(delay: .milliseconds(80))
        try app.confirm()
        try app.provision()
        app.setup.dropped()
        try await Task.sleep(for: .milliseconds(200))
        #expect(app.saved.isEmpty && app.endings.isEmpty)
        try app.confirm()
        try app.provision()
        try await app.waitForEnd()
        #expect(app.endings == [.paired(account: "owner")])
        #expect(app.saved.count == 1)
    }

    @Test func onlyOneClearTokenIsPickedUp() {
        #expect(MuseToken.find(in: "mgst_1234567890") == "mgst_1234567890")
        #expect(MuseToken.find(in: " Your token: mgst_Ab-12_345678\n") == "mgst_Ab-12_345678")
        #expect(MuseToken.find(in: "mgst_1234567890 mgst_1234567890") == "mgst_1234567890")
        #expect(MuseToken.find(in: "mgst_1234567890 mgst_0987654321") == nil)
        for text in ["", "mgst_", "mgst_abc", "sk-1234567890123", "mgst_" + String(repeating: "a", count: 200)] {
            #expect(MuseToken.find(in: text) == nil)
        }
    }

    @Test func theTokenIsRememberedUntilItIsRemoved() {
        let store = MuseToken(service: "com.skymuse.tests." + UUID().uuidString)
        defer { store.delete() }
        #expect(store.load() == nil)
        #expect(store.save("mgst_1234567890") && store.save("mgst_0987654321"))
        #expect(store.load() == "mgst_0987654321")
        store.delete()
        #expect(store.load() == nil)
    }
}
