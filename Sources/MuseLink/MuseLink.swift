// Adapted from MuseDive for iPhone (Sources/Device/MuseBridge.swift, commit 9f3711b), Copyright 2026 notef,
// which translates parts of the Muse Gadget SDK (muse_api.py and link_client.py, commit 6a1630e),
// Copyright (c) Meta Platforms, Inc. and affiliates. Both under the Apache License, Version 2.0. See NOTICE.

import Foundation
import Observation

/// Connects this iPhone to the owner's Muse as a gadget, while the owner has a session running.
@MainActor @Observable
public final class MuseLink {
    public enum State: Equatable, Sendable {
        case unpaired, idle, connecting, connected
        case waiting(String)
        /// Muse no longer accepts this pairing.
        case rejected(String)
    }
    /// The number is how many seconds Muse will still wait for the reply.
    public typealias Handler = @MainActor (MuseCommand, Double) async -> MuseReply

    public private(set) var state: State
    public private(set) var paired: Bool
    public private(set) var avatarCacheKey: String?
    public private(set) var pairingGeneration = 0
    /// Goes up when a pairing may belong to someone else than the one before it.
    public private(set) var accountChanges = 0
    @ObservationIgnored public var onCommand: Handler? {
        didSet { commandGeneration &+= 1 }
    }
    @ObservationIgnored private var commandGeneration: UInt64 = 0

    /// A command may wait in the queue. It cannot inherit a later phone binding.
    func commandAtReceipt() -> Handler? {
        guard let onCommand else { return nil }
        let generation = commandGeneration
        return { [weak self] command, seconds in
            guard self?.commandGeneration == generation, !Task.isCancelled else {
                return .fail("the session has ended")
            }
            return await onCommand(command, seconds)
        }
    }

    static let userAgent = "skymuse-ios/0.1.0"
    private let credentials: MuseCredentials
    @ObservationIgnored private var record: MusePairingRecord?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var session: MuseSession?
    /// The keychain refused the newest tokens. The stored ones no longer work, so saving is tried again.
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var renewal: (token: String, task: Task<Renewal, Never>)?
    @ObservationIgnored private let http: URLSession
    /// The chat that spoken messages go to, apart from the owner's main one.
    @ObservationIgnored private var log = MuseChatLog(chat: "")
    private static let chatKey = "skymuse.chat"

    public convenience init() { self.init(credentials: MuseCredentials(), configuration: .ephemeral) }

    init(credentials: MuseCredentials, configuration: URLSessionConfiguration) {
        self.credentials = credentials
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 25
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        http = URLSession(configuration: configuration)
        record = credentials.load()
        paired = record != nil
        state = record == nil ? .unpaired : .idle
        if let record {
            avatarCacheKey = UserDefaults.standard.string(forKey: "skymuse.avatar." + record.avatarOwner)
                ?? record.avatarKey(vm: record.preferred_vm_id)
        }
    }

    // MARK: - Pairing

    public func pair(scanned text: String) throws {
        guard let parsed = MuseCredentials.decode(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw MuseCommandError("That isn’t a Muse pairing code. Scan the code shown by Muse Pair.")
        }
        try adopt(parsed)
    }

    /// Replaces the pairing. The earlier one stays if this one can't be saved.
    func adopt(_ next: MusePairingRecord) throws {
        disconnect()
        guard credentials.save(next) else {
            throw MuseCommandError("Couldn’t save the pairing. Unlock your iPhone and try again.")
        }
        if next.username.isEmpty || next.username != record?.username {
            accountChanges += 1
            UserDefaults.standard.removeObject(forKey: Self.chatKey)
        }
        pairingGeneration += 1
        record = next
        avatarCacheKey = next.avatarKey(vm: next.preferred_vm_id)
        unsaved = false
        paired = true
        state = .idle
    }

    /// Whether Muse answers to these credentials.
    func accepts(_ record: MusePairingRecord) async -> Bool {
        let (vms, _) = await fetchVMs(record)
        return MuseVMSelector.select(from: vms, preferred: record.preferred_vm_id) != nil
    }

    public func forget() {
        disconnect()
        pairingGeneration += 1
        if let record { UserDefaults.standard.removeObject(forKey: "skymuse.avatar." + record.avatarOwner) }
        avatarCacheKey = nil
        credentials.delete()
        record = nil
        paired = false
        state = .unpaired
    }

    private func bindAvatar(_ pairing: MusePairingRecord, vm: String) {
        let key = pairing.avatarKey(vm: vm)
        guard avatarCacheKey != key else { return }
        avatarCacheKey = key
        UserDefaults.standard.set(key, forKey: "skymuse.avatar." + pairing.avatarOwner)
    }

    /// Resolve the same VM as a live call without opening a control stream or changing link state.
    public func fetchAvatar(dark: Bool) async throws -> MuseAvatarPack {
        typealias Failure = MuseAvatarTransportError
        guard var pairing = record else { throw Failure.unpaired }
        let generation = pairingGeneration
        var (vms, status) = await fetchVMs(pairing)
        try Task.checkCancellation()
        guard generation == pairingGeneration else { throw CancellationError() }
        if status == 401 {
            if record == pairing {
                // Join any concurrent call refresh. Never lose rotated tokens on cancellation.
                let renewal = await renew(pairing)
                guard generation == pairingGeneration else { throw CancellationError() }
                if record == pairing {
                    switch renewal {
                    case .renewed(let next): record = next; store(next)
                    case .refused: throw Failure.rejected
                    case .unreachable: throw Failure.unavailable
                    }
                }
            }
            try Task.checkCancellation()
            guard let updated = record else { throw Failure.unpaired }
            pairing = updated
            (vms, status) = await fetchVMs(pairing)
        }
        try Task.checkCancellation()
        guard generation == pairingGeneration else { throw CancellationError() }
        if let status, status != 200 { throw Failure.status(status) }
        guard let choice = MuseVMSelector.select(from: vms, preferred: pairing.preferred_vm_id) else {
            throw Failure.unavailable
        }
        bindAvatar(pairing, vm: choice.sessionId)
        let key = avatarCacheKey
        let pack = try await MuseAvatarTransport.fetch(host: MuseServerHosts.noiseHost(pairing.noise_host),
                                                        vm: choice.sessionId, token: choice.vm.vmAuthToken, dark: dark)
        try Task.checkCancellation()
        guard generation == pairingGeneration, avatarCacheKey == key else { throw CancellationError() }
        return pack
    }

    // MARK: - Connection

    public func connect() {
        guard paired, loop == nil else { return }
        state = .connecting
        let chat = UserDefaults.standard.string(forKey: Self.chatKey) ?? UUID().uuidString.lowercased()
        UserDefaults.standard.set(chat, forKey: Self.chatKey)
        log = MuseChatLog(chat: chat)
        loop = Task { [weak self] in await self?.run() }
    }

    /// Works at once and without the network.
    public func disconnect() {
        loop?.cancel()
        loop = nil
        session?.close()
        session = nil
        state = paired ? .idle : .unpaired
        if unsaved, let record { unsaved = !credentials.save(record) }
    }

    /// False when there is no registered connection yet, or a call is already on.
    public func startVoice(_ handlers: MuseVoiceHandlers) -> Bool { session?.startVoice(handlers) ?? false }
    public func speak(_ pcm: Data) { session?.speak(pcm) }
    public func endVoice() { session?.endVoice() }

    /// Talks in messages instead of a call. False when there is no registered connection yet, or it is already open.
    public func startMessages(_ handlers: MuseMessageHandlers) -> Bool { session?.startMessages(log, handlers) ?? false }
    /// Sends one spoken sentence, as `MuseSpeech` returns it.
    public func say(_ wav: Data) { session?.say(wav) }
    /// Takes back sentences that haven't left yet. True when there were any.
    public func dropUnsent() -> Bool { session?.dropUnsent() ?? false }
    public func endMessages() { session?.endMessages() }

    /// Saves a picture among the owner's own Muse files.
    public func upload(_ jpeg: Data, to path: String) async -> Bool {
        await session?.upload(jpeg, to: path) ?? false
    }

    private func run() async {
        var delay = 2.0
        var renewed = false
        while !Task.isCancelled, let current = record {
            state = .connecting
            let (vms, status) = await fetchVMs(current)
            guard !Task.isCancelled else { return }
            // The tokens were replaced while this request was on its way.
            if status == 401, record?.access_token != current.access_token { continue }
            if status == 401, !renewed {
                switch await renew(current) {
                case .renewed(let next):
                    // The old token is spent. Keep the new one even if the session was stopped meanwhile.
                    renewed = true
                    guard record?.refresh_token == current.refresh_token else { continue }
                    record = next
                    store(next)
                    continue
                case .refused:
                    guard !Task.isCancelled else { return }
                    // The refusal was about a pairing that has been replaced since.
                    guard record?.refresh_token == current.refresh_token else { continue }
                    loop = nil
                    state = .rejected("Muse no longer accepts this pairing. Pair again.")
                    return
                case .unreachable: break
                }
            }
            guard !Task.isCancelled else { return }
            guard let choice = MuseVMSelector.select(from: vms, preferred: current.preferred_vm_id) else {
                state = .waiting("Can’t reach Muse. Trying again.")
                guard await pause(&delay) else { return }
                renewed = false
                continue
            }
            bindAvatar(current, vm: choice.sessionId)
            let live = MuseSession(host: MuseServerHosts.noiseHost(current.noise_host), vm: choice.sessionId,
                                   token: choice.vm.vmAuthToken, node: current.node_id,
                                   registered: { [weak self] in self?.state = .connected },
                                   handlerAtReceipt: { [weak self] in self?.commandAtReceipt() })
            session = live
            let outcome = await live.run()
            guard !Task.isCancelled else { return }
            if session === live { session = nil }
            if state == .connected { delay = 2 }
            renewed = false
            if outcome == .unpaired {
                forget()
                state = .rejected("Muse removed this iPhone. Pair again to use it.")
                return
            }
            state = .waiting("Connection lost. Reconnecting.")
            guard await pause(&delay) else { return }
        }
    }

    private func store(_ next: MusePairingRecord) {
        unsaved = !credentials.save(next)
        guard unsaved else { return }
        Task { [weak self] in
            for delay in [1.0, 5, 30] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, unsaved, record == next else { return }
                unsaved = !credentials.save(next)
            }
        }
    }

    private func pause(_ delay: inout Double) async -> Bool {
        do { try await Task.sleep(for: .seconds(delay)) } catch { return false }
        delay = min(delay * 2, 20)
        return !Task.isCancelled
    }

    // MARK: - Muse account

    private func request(_ record: MusePairingRecord, _ path: String, bearer: String) -> URLRequest? {
        guard let url = URL(string: MuseServerHosts.apiRoot(record.api_url_v2) + path) else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func fetchVMs(_ record: MusePairingRecord) async -> ([MuseVM], Int?) {
        guard var request = request(record, "/fetch_vms", bearer: record.access_token) else { return ([], nil) }
        request.setValue("1.0.0", forHTTPHeaderField: "X-API-Version")
        guard let (data, response) = try? await http.data(for: request) else { return ([], nil) }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = json["vm_list"] as? [[String: Any]] else { return ([], status) }
        return (list.compactMap { entry in
            let url = entry["vm_ws_url"] as? String ?? entry["vm_url"] as? String ?? ""
            guard !url.isEmpty, let token = entry["vm_auth_token"] as? String, !token.isEmpty else { return nil }
            return MuseVM(vmId: entry["vm_id"] as? String ?? "", vmName: entry["vm_name"] as? String ?? "",
                          vmURL: url, vmAuthToken: token, isDefault: entry["default"] as? Bool ?? false)
        }, status)
    }

    enum Renewal { case renewed(MusePairingRecord), refused, unreachable }

    /// A refresh token works once. A session stopped and started again during a renewal joins it instead of
    /// spending the same token twice. The request also outlives a stop, so the new tokens are never thrown away.
    func renew(_ record: MusePairingRecord) async -> Renewal {
        if let renewal, renewal.token == record.refresh_token { return await renewal.task.value }
        let task = Task { await requestRenewal(record) }
        renewal = (record.refresh_token, task)
        defer { if renewal?.token == record.refresh_token { renewal = nil } }
        return await task.value
    }

    private func requestRenewal(_ record: MusePairingRecord) async -> Renewal {
        let spent = record.refresh_token.split(separator: ":").last.map(String.init) ?? record.refresh_token
        guard var request = request(record, "/device_token/refresh", bearer: "hatch_refresh:" + spent) else { return .unreachable }
        var body = ["device_id": record.node_id]
        if let token = record.sdk_token, !token.isEmpty { body["sdk_token"] = token }
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let (data, response) = try? await http.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .unreachable }
        // Only a clear refusal ends the pairing. A server fault or a busy server does not.
        if [400, 401, 403].contains(status) { return .refused }
        guard status == 200, var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unreachable }
        if let payload = json["payload"] as? [String: Any] { json = payload }
        guard let access = json["access_token"] as? String, !access.isEmpty,
              let refresh = json["refresh_token"] as? String, !refresh.isEmpty else { return .unreachable }
        var next = record
        next.access_token = access
        next.refresh_token = refresh
        return .renewed(next)
    }
}
