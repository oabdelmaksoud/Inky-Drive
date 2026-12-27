import Foundation

extension MuseCommandError {
    public static let frameTimeout = MuseCommandError("the phone's screen could not be read. Check device.health")
    public static let frameExpired = MuseCommandError("the screen expired while reading it")
}

/// Apple can wait through a gap in screen sharing without sending the preceding action again.
@MainActor
public enum AppleScreenRead {
    public static func read(_ send: @escaping @MainActor (MuseCommand) async throws -> MuseReply) async throws -> MuseReply {
        try await read(within: .seconds(30), send)
    }

    static func read(within budget: Duration, _ send: @escaping @MainActor (MuseCommand) async throws -> MuseReply) async throws -> MuseReply {
        // One deadline also cancels a read still waiting on the phone or OCR.
        let deadline = ContinuousClock.now + budget
        let timeout = MuseReply.fail(MuseCommandError.frameTimeout.message)
        return try await withThrowingTaskGroup(of: MuseReply.self) { group in
            defer { group.cancelAll() }
            group.addTask { @MainActor in
                for attempt in 1...6 {
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else { return timeout }
                    let reply = try await send(.screen(image: false, upload: false))
                    try Task.checkCancellation()
                    guard ContinuousClock.now < deadline else { return timeout }
                    guard attempt < 6, !reply.succeeded, let error = reply.body["error"] as? String,
                          error == MuseCommandError.frameTimeout.message || error == MuseCommandError.frameExpired.message else {
                        return reply
                    }
                }
                return timeout
            }
            group.addTask {
                try await Task.sleep(until: deadline, clock: .continuous)
                return timeout
            }
            let reply = try await group.next()
            try Task.checkCancellation()
            return reply ?? timeout
        }
    }
}
