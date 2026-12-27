import CryptoKit
import Foundation

/// Errors intentionally exclude user identity, server paths and response text.
public enum MuseAvatarTransportError: Error, Sendable, Equatable {
    case unpaired, unavailable, rejected, invalidResponse, oversized, timedOut, status(Int)
}

extension MusePairingRecord {
    /// Pairing, not session tokens, determines ownership. Persist only digests for offline lookup.
    var avatarOwner: String {
        let fields = [node_id, username, MuseServerHosts.apiRoot(api_url_v2),
                      MuseServerHosts.noiseHost(noise_host), preferred_vm_id]
        return SHA256.hash(data: Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    func avatarKey(vm: String) -> String {
        SHA256.hash(data: Data((avatarOwner + vm).utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Isolated read-only session. No registration, command handler, microphone or phone access.
@MainActor
enum MuseAvatarTransport {
    typealias Failure = MuseAvatarTransportError

    static func fetch(host: String, vm: String, token: String, dark: Bool) async throws -> MuseAvatarPack {
        guard let (client, socket) = MuseSession.makeSocket(host: host, vm: vm, token: token) else {
            throw Failure.unavailable
        }
        let expiry = ContinuousClock.now + .seconds(35)
        let timeout = Task {
            try await Task.sleep(until: expiry, clock: .continuous)
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer {
            timeout.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
            client.invalidateAndCancel()
        }
        do {
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                socket.resume()
                let transport = try await MuseSession.handshake(socket) { try await receive(socket) }
                return try await MuseAvatarPack.fetch(dark: dark) { path, limit in
                    for attempt in 0...2 {
                        do { return try await get(path, limit: limit, socket: socket, transport: transport) }
                        catch Failure.status(202) where attempt < 2 {
                            try await Task.sleep(for: .seconds(5))
                        }
                    }
                    throw Failure.unavailable
                }
            } onCancel: {
                socket.cancel(with: .goingAway, reason: nil)
            }
        } catch {
            try Task.checkCancellation()
            if ContinuousClock.now >= expiry { throw Failure.timedOut }
            if let failure = error as? Failure { throw failure }
            if let url = error as? URLError { throw URLError(url.code) }
            throw Failure.unavailable
        }
    }

    private static func receive(_ socket: URLSessionWebSocketTask) async throws -> Data {
        try Task.checkCancellation()
        guard case .data(let data) = try await socket.receive() else { throw Failure.invalidResponse }
        return data
    }

    private static func get(_ path: String, limit: Int, socket: URLSessionWebSocketTask,
                            transport: MuseNoiseTransport) async throws -> Data {
        try Task.checkCancellation()
        let request = try transport.encryptHttpRequest(method: "GET", path: path, service: .gadget)
        for frame in request.frames { try await socket.send(.data(frame)) }
        var reply = MuseAvatarReply(limit: limit)
        while true {
            guard let frame = try transport.decryptFrame(try await receive(socket)) else { continue }
            guard frame.streamId == request.streamId else { continue }
            if let complete = try reply.append(frame.payload) { return complete }
        }
    }
}

/// A plain GET can span multiple application body frames, independent of Noise framing.
struct MuseAvatarReply {
    let limit: Int
    private(set) var data = Data()
    private(set) var started = false

    mutating func append(_ payload: MuseServiceFrame.Payload?) throws -> Data? {
        typealias Failure = MuseAvatarTransportError
        let chunk: Data, end: Bool
        switch payload {
        case .response(let response) where !started:
            guard response.status == 200 else { throw Failure.status(Int(response.status)) }
            started = true
            (chunk, end) = (response.body, response.endBody)
        case .bodyChunk(let body) where started:
            (chunk, end) = (body.data, body.endBody)
        default: throw Failure.invalidResponse
        }
        guard chunk.count <= limit - data.count else { throw Failure.oversized }
        data.append(chunk)
        return end ? data : nil
    }
}
