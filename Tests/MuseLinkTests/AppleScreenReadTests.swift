import Testing
@testable import MuseLink

@MainActor
struct AppleScreenReadTests {
    @Test func lateFrameRecoversWithoutRepeatingInput() async throws {
        var sent: [MuseCommand] = []
        let reply = try await AppleScreenRead.read { command in
            sent.append(command)
            switch sent.count {
            case 1...4: return .fail(MuseCommandError.frameTimeout.message)
            case 5: return .fail(MuseCommandError.frameExpired.message)
            default: return .ok()
            }
        }
        #expect(reply.succeeded)
        #expect(sent == Array(repeating: .screen(image: false, upload: false), count: 6))
    }

    @Test func stopsOnSuccessPauseOrExhaustion() async throws {
        for (result, expected) in [(MuseReply.ok(), 1), (.fail("paused"), 1), (.fail(MuseCommandError.frameTimeout.message), 6)] {
            var count = 0
            let reply = try await AppleScreenRead.read { _ in
                count += 1
                return result
            }
            #expect(count == expected)
            #expect(reply.succeeded == result.succeeded)
        }
    }

    @Test func deadlineCancelsReadInProgress() async throws {
        var cancelled = false
        let reply = try await AppleScreenRead.read(within: .milliseconds(200)) { _ in
            do { try await Task.sleep(for: .seconds(5)) }
            catch is CancellationError { cancelled = true }
            return .ok()
        }
        #expect(cancelled)
        #expect(reply.body["error"] as? String == MuseCommandError.frameTimeout.message)
    }

    @Test func cancellationStopsRetry() async throws {
        var count = 0
        let task = Task { @MainActor in
            try await AppleScreenRead.read { _ in
                count += 1
                withUnsafeCurrentTask { $0?.cancel() }
                return .fail(MuseCommandError.frameTimeout.message)
            }
        }
        do {
            _ = try await task.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {}
        #expect(count == 1)
    }
}
