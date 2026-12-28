// Adapted from MuseDive for iPhone (Sources/Device/MuseBridge.swift, commit 9f3711b), Copyright 2026 notef,
// which translates parts of the Muse Gadget SDK (link_client.py, commit 6a1630e),
// Copyright (c) Meta Platforms, Inc. and affiliates. Both under the Apache License, Version 2.0. See NOTICE.

import Foundation

/// Runs commands one at a time, in the order they came, and drops those Muse has stopped waiting for.
@MainActor
final class MuseCommandQueue {
    private var tail: Task<Void, Never>?
    private var closed = false

    func add(limit: Double, now: @escaping @MainActor () -> Double = { ProcessInfo.processInfo.systemUptime },
             work: @escaping @MainActor (Double) async -> MuseReply, done: @escaping @MainActor (MuseReply) async -> Void) {
        guard !closed else { return }
        let arrived = now()
        let before = tail
        tail = Task { [weak self] in
            // Closing cancels the newest task only, so pass that on to the ones it waits for.
            await withTaskCancellationHandler { await before?.value } onCancel: { before?.cancel() }
            guard !Task.isCancelled, self?.closed == false else { return }
            let left = limit - (now() - arrived)
            guard left > limit / 2 else {
                await done(.fail("not done: another action took too long. Read the screen before trying again"))
                return
            }
            let reply = await work(left)
            guard !Task.isCancelled else { return }
            await done(reply)
        }
    }

    func close() {
        closed = true
        tail?.cancel()
        tail = nil
    }
}

/// The part of a socket that sending and closing need, so that both can be tested without a network.
protocol MuseSocket: AnyObject, Sendable {
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}
extension URLSessionWebSocketTask: MuseSocket {}

/// One encrypted connection to the owner's Muse.
@MainActor
final class MuseSession {
    enum Outcome: Equatable { case closed, unpaired }

    private let host: String, vm: String, token: String, node: String
    private let registered: @MainActor () -> Void
    private let handlerAtReceipt: @MainActor () -> MuseLink.Handler?
    private let queue = MuseCommandQueue()
    private var socket: (any MuseSocket)?
    private var client: URLSession?
    private var transport: MuseNoiseTransport?
    private var controlStream: Int64 = 0
    private var registerID = ""
    private var decoder = MuseControlDecoder()
    private var ping: Task<Void, Never>?
    private var lastSend: Task<Void, Error>?
    private(set) var voice: (call: MuseVoiceCall, stream: Int64)?
    private var conversation: MuseConversation?
    private var conversationLost: (@MainActor () -> Void)?
    /// The last hang-up on its way out. Closing waits for it.
    private var farewell: Task<Void, Error>?
    private var isRegistered = false
    private var uploads: [Int64: CheckedContinuation<Bool, Never>] = [:]

    init(host: String, vm: String, token: String, node: String,
         registered: @escaping @MainActor () -> Void, handlerAtReceipt: @escaping @MainActor () -> MuseLink.Handler?) {
        self.host = host
        self.vm = vm
        self.token = token
        self.node = node
        self.registered = registered
        self.handlerAtReceipt = handlerAtReceipt
    }

    /// Nothing is done or heard after this. A call is still hung up in the background, because Muse keeps
    /// one that only loses its connection open for a while.
    func close() {
        queue.close()
        ping?.cancel()
        hangUp(.lost)
        let lost = conversationLost
        conversation?.stop(lost: true)
        endMessages()
        lost?()
        let farewell = farewell
        if let socket {
            let client = client
            let drop = { @MainActor in
                socket.cancel(with: .normalClosure, reason: nil)
                client?.invalidateAndCancel()
            }
            if let farewell {
                let limit = Task {
                    try? await Task.sleep(for: .seconds(3))
                    drop()
                }
                Task {
                    guard (try? await farewell.value) != nil else { return }
                    try? await Task.sleep(for: .milliseconds(700))
                    limit.cancel()
                }
            } else { drop() }
        }
        socket = nil
        client = nil
        transport = nil
        isRegistered = false
        let waiting = uploads
        uploads.removeAll()
        waiting.values.forEach { $0.resume(returning: false) }
    }

    /// For tests: a connection that is already registered.
    func adopt(_ socket: any MuseSocket, _ transport: MuseNoiseTransport) {
        self.socket = socket
        self.transport = transport
        isRegistered = true
    }

    static func makeSocket(host: String, vm: String, token: String) -> (URLSession, URLSessionWebSocketTask)? {
        var address = URLComponents()
        address.scheme = "wss"
        address.host = host
        address.path = "/v1/noise"
        // Muse takes calls only on a connection that names an app. This is the one its SDK uses.
        address.queryItems = [URLQueryItem(name: "vm_id", value: vm), URLQueryItem(name: "app_id", value: "hatch-web")]
        guard let url = address.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue(MuseLink.userAgent, forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        let client = URLSession(configuration: configuration)
        let socket = client.webSocketTask(with: request)
        socket.maximumMessageSize = 4 * 1024 * 1024
        return (client, socket)
    }

    func run() async -> Outcome {
        defer { close() }
        guard let (client, socket) = Self.makeSocket(host: host, vm: vm, token: token) else { return .closed }
        self.client = client
        self.socket = socket
        socket.resume()
        do {
            transport = try await Self.handshake(socket) { try await self.receive(socket) }
            try await register()
            startPing(socket)
            while !Task.isCancelled {
                guard let transport else { return .closed }
                guard let frame = try transport.decryptFrame(try await receive(socket)) else { continue }
                if let outcome = try handle(frame) { return outcome }
            }
        } catch {
            // Every fault means the same to the owner: the connection is gone and is tried again.
        }
        return .closed
    }

    static func handshake(_ socket: URLSessionWebSocketTask,
                          next: () async throws -> Data) async throws -> MuseNoiseTransport {
        let initiator = MuseNoiseXXInitiator()
        try initiator.initialize()
        try await socket.send(.data(try initiator.writeMessage1()))
        _ = try initiator.readMessage2(try await next())
        try await socket.send(.data(try initiator.writeMessage3()))
        let (send, receive) = try initiator.split()
        return MuseNoiseTransport(send: send, recv: receive)
    }

    private func register() async throws {
        guard let transport else { throw MuseNoiseError.protocolError("not connected") }
        let opened = try transport.startStreamRequest(method: "POST", path: "/api/gadget/control", service: .gadget)
        controlStream = opened.streamId
        try await enqueue(opened.frames).value
        registerID = UUID().uuidString.lowercased()
        // Muse accepts these device fields for a gadget. Only the names are this app's own.
        try await sendControl([
            "type": "req", "id": registerID, "method": "link.register",
            "params": ["node_id": node, "display_name": MuseCatalog.displayName, "platform": "linux", "version": "0.2.0",
                       "device_family": "gadget", "model_id": "advpilot-iphone",
                       "metadata": ["model_name": MuseCatalog.displayName],
                       "is_wakeup_supported": false, "commands_v2": MuseCatalog.commands] as [String: Any],
        ])
    }

    private func startPing(_ socket: URLSessionWebSocketTask) {
        ping = Task { [weak socket] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                socket?.sendPing { [weak socket] error in
                    if error != nil { socket?.cancel(with: .goingAway, reason: nil) }
                }
            }
        }
    }

    // MARK: - Receiving

    private func receive(_ socket: URLSessionWebSocketTask) async throws -> Data {
        while true {
            // A task of its own: stopping must not cut the socket before a call is hung up.
            if case .data(let data) = try await Task(operation: { try await socket.receive() }).value { return data }
        }
    }

    private func handle(_ frame: MuseServiceFrame) throws -> Outcome? {
        if let voice, frame.streamId == voice.stream {
            voice.call.receive(frame.payload)
            return nil
        }
        guard frame.streamId == controlStream else {
            if conversation?.receive(frame.streamId, frame.payload) == true { return nil }
            finishUpload(frame)
            return nil
        }
        switch frame.payload {
        case .reset: return .closed
        case .response(let response):
            guard (200..<300).contains(response.status) else { return .closed }
            return try control(response.body) ?? (response.endBody ? .closed : nil)
        case .bodyChunk(let chunk): return try control(chunk.data) ?? (chunk.endBody ? .closed : nil)
        case .request, nil: return nil
        }
    }

    private func control(_ data: Data) throws -> Outcome? {
        for message in try decoder.feed(data) {
            if message["id"] as? String == registerID, message["method"] == nil {
                if message["error"] != nil || message["ok"] as? Bool == false { return .closed }
                isRegistered = true
                registered()
            } else if ["link.unpaired", "node.unpaired"].contains(message["event"] as? String) {
                return .unpaired
            } else if message["method"] as? String == "link.invoke" {
                invoke(message)
            }
        }
        return nil
    }

    private func invoke(_ message: [String: Any]) {
        guard let id = message["id"] as? String, !id.isEmpty else { return }
        let done: @MainActor (MuseReply) async -> Void = { [weak self] in await self?.answer(id, $0) }
        guard let name = message["command"] as? String else {
            Task { await done(.fail("command must be text")) }
            return
        }
        if name == "device.guide" {
            Task { await done(.ok(["format": "markdown", "guide": MuseCatalog.guide])) }
            return
        }
        guard let handler = handlerAtReceipt() else {
            Task { await done(.fail("phone control is not ready")) }
            return
        }
        do {
            let command = try MuseCommand.parse(name, message["params"] as? [String: Any] ?? [:])
            // Health must answer even while an action is running.
            if command == .health {
                Task { [handler] in await done(await handler(command, 15)) }
                return
            }
            queue.add(limit: MuseCatalog.timeoutSeconds(name) ?? 30, work: { [handler] left in await handler(command, left) }, done: done)
        } catch {
            Task { await done(.fail(error.localizedDescription)) }
        }
    }

    // MARK: - Voice

    /// The call goes over this connection because Muse offers a caller's phone commands only when the phone
    /// is registered on the call's own connection, and looks once, as the call starts.
    func startVoice(_ handlers: MuseVoiceHandlers) -> Bool {
        guard isRegistered, voice == nil, let transport else { return false }
        var stream: Int64 = 0
        let whole = MuseVoiceHandlers(ready: handlers.ready, beginsSound: handlers.beginsSound,
                                      sound: handlers.sound, said: handlers.said, interrupted: handlers.interrupted,
                                      ended: { [weak self] end in
            self?.hangUp(end)
            handlers.ended(end)
        })
        let call = MuseVoiceCall(node: node, handlers: whole) { [weak self] data in
            guard let self, let transport = self.transport,
                  let frames = try? transport.encryptBodyChunk(streamId: stream, data: data) else { return nil }
            return enqueue(frames)
        }
        guard let opened = try? transport.startStreamRequest(
            method: "POST", path: "/voice/realtime?call_id=" + call.id,
            headers: [MuseHeader(key: "content-type", value: "application/x-ndjson; charset=utf-8")]) else { return false }
        stream = opened.streamId
        voice = (call, stream)
        _ = enqueue(opened.frames)
        call.begin()
        return true
    }

    func speak(_ pcm: Data) { voice?.call.speak(pcm) }

    func endVoice() { voice?.call.finish(.finished) }

    private func hangUp(_ end: MuseVoiceEnd) {
        guard let (call, stream) = voice else { return }
        voice = nil
        call.finish(end)
        guard let transport,
              let request = try? transport.encryptHttpRequest(
                method: "POST", path: "/voice/end-call",
                body: MuseVoiceWire.end(call: call.id, thread: call.thread, from: call.started, to: Date()),
                headers: [MuseHeader(key: "content-type", value: "application/json")]),
              let last = try? transport.encryptBodyChunk(streamId: stream, data: Data(), endBody: true) else { return }
        farewell = enqueue(request.frames + last)
    }

    // MARK: - Messages

    /// False when there is no registered connection yet, or a conversation is already open.
    func startMessages(_ log: MuseChatLog, _ handlers: MuseMessageHandlers) -> Bool {
        guard isRegistered, conversation == nil else { return false }
        let next = MuseConversation(node: node, log: log, handlers: handlers, request: { [weak self] path, body, accept in
            guard let self, let sent = try? transport?.encryptHttpRequest(method: "POST", path: path, body: body, headers: [
                MuseHeader(key: "x-request-id", value: UUID().uuidString.lowercased()),
                MuseHeader(key: "x-app-id", value: "hatch-web"),
                MuseHeader(key: "content-type", value: "application/json"), MuseHeader(key: "accept", value: accept),
            ]) else { return nil }
            return (sent.streamId, enqueue(sent.frames))
        }, cancel: { [weak self] stream in
            guard let self, let frames = try? transport?.encryptReset(streamId: stream) else { return }
            _ = enqueue(frames)
        })
        conversation = next
        conversationLost = handlers.lost
        next.begin()
        return true
    }

    func say(_ wav: Data) { conversation?.say(wav) }
    func dropUnsent() -> Bool { conversation?.dropUnsent() ?? false }

    func endMessages() {
        conversation?.stop()
        conversation = nil
        conversationLost = nil
    }

    // MARK: - Sending

    /// Frames are numbered when they are encrypted, so they must leave in that order. Nothing may be awaited
    /// between encrypting and calling this.
    private func enqueue(_ frames: [Data]) -> Task<Void, Error> {
        let before = lastSend
        let socket = socket
        let task = Task {
            try await before?.value
            guard let socket else { throw MuseNoiseError.protocolError("not connected") }
            for frame in frames { try await socket.send(.data(frame)) }
        }
        lastSend = task
        return task
    }

    private func sendControl(_ message: [String: Any]) async throws {
        guard let transport else { throw MuseNoiseError.protocolError("not connected") }
        let framed = try MuseControlFraming.encode(message)
        guard framed.count <= MuseControlFraming.maxControlMessageBytes else { throw MuseNoiseError.payloadTooLarge(framed.count) }
        try await enqueue(try transport.encryptBodyChunk(streamId: controlStream, data: framed, service: .gadget)).value
    }

    private func answer(_ id: String, _ reply: MuseReply) async {
        try? await sendControl(Self.result(id, reply))
    }

    /// Leaves the picture out when the whole reply would be too large for Muse to take.
    static func result(_ id: String, _ reply: MuseReply) -> [String: Any] {
        let whole = reply.body.merging(["method": "link.result", "id": id]) { _, new in new }
        let size = (try? MuseControlFraming.encode(whole).count) ?? .max
        guard size > MuseControlFraming.maxControlMessageBytes, var payload = whole["payload"] as? [String: Any] else { return whole }
        payload["data_base64"] = nil
        payload["format"] = nil
        payload["image_omitted"] = "exceeded_256kb_budget"
        return whole.merging(["payload": payload]) { _, new in new }
    }

    func upload(_ jpeg: Data, to path: String) async -> Bool {
        guard let transport else { return false }
        let boundary = "skymuse-" + UUID().uuidString
        var body = Data()
        for (name, value) in [("path", path), ("overwrite", "true"), ("create_parent", "true")] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"screen.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        guard let sent = try? transport.encryptHttpRequest(
            method: "POST", path: "/fs/upload", body: body, service: .daemon,
            headers: [MuseHeader(key: "content-type", value: "multipart/form-data; boundary=" + boundary)]) else { return false }
        let id = sent.streamId
        return await withCheckedContinuation { waiter in
            // Waiting starts before sending: the answer can come while the last piece is still on its way.
            uploads[id] = waiter
            let sending = enqueue(sent.frames)
            Task { [weak self] in
                if (try? await sending.value) != nil { try? await Task.sleep(for: .seconds(8)) }
                self?.uploads.removeValue(forKey: id)?.resume(returning: false)
            }
        }
    }

    private func finishUpload(_ frame: MuseServiceFrame) {
        let accepted: Bool
        switch frame.payload {
        case .response(let response): accepted = (200..<300).contains(response.status)
        case .reset: accepted = false
        default: return
        }
        uploads.removeValue(forKey: frame.streamId)?.resume(returning: accepted)
    }
}
