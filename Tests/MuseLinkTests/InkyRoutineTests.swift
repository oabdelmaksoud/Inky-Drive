import Testing
import Foundation
@testable import MuseLink

@MainActor @Suite struct InkyRoutineTests {
    private var example: InkyRoutine {
        InkyRoutine(name: "General settings", script: "Open Settings\nTap General\nSee About")!
    }

    @Test func roundTrip() throws {
        let original = example
        #expect(try JSONDecoder().decode(InkyRoutine.self, from: JSONEncoder().encode(original)) == original)
        #expect(InkyRoutine.key("  Run   Routine GENERAL settings. ") == "run routine general settings")
        #expect(InkyRoutine.demonstration(.init(steps: [.type(text: "private")])) == nil)
        #expect(InkyRoutine.demonstration(.init(steps: [.tap(labels: ["A\nTap B"])])) == nil)
        #expect(InkyRoutine.demonstration(.init(steps: [.open(names: ["Settings"]), .tap(labels: ["General"])])) == ["Open Settings", "Tap General"])
    }

    @Test(arguments: ["Tap A\nSee A", "Open Settings\nTap General", "Open Settings\nType PIN\nSee OK",
                      "Open A\nTap  \nSee A", "Open A\n" + String(repeating: "Back\n", count: 15) + "See B"])
    func invalid(_ script: String) {
        #expect(InkyRoutine(name: "test", script: script) == nil)
    }

    @Test func exactLabels() {
        let items = ["Send money", "Send", "SEND", "Unpaid"].map { MuseText($0, .zero) }
        #expect(InkyRoutine.exact("Paid", in: items).isEmpty)
        #expect(InkyRoutine.exact("Send", in: items).count == 2)
        #expect(InkyRoutine.exact("Send money", in: items).count == 1)
    }

    @Test func missingEvidenceStops() async throws {
        var count = 0
        let message = try await example.run(progress: { _ in }) { plan in
            #expect(plan.exactLabels)
            count += 1
            return .ok(["settled": true])
        }
        #expect(count == 1)
        #expect(message.hasPrefix("Stopped"))
    }

    @Test(arguments: ["missing", "moving", "unchanged"])
    func delayedTapUsesFreshReadOnlyProof(_ mode: String) async throws {
        var calls: [MusePlan.Step] = []
        let message = try await example.run(progress: { _ in }) { plan in
            #expect(plan.exactLabels)
            calls += plan.steps
            switch calls.count {
            case 1:
                return .ok(["settled": true, "screen_changed": true, "texts": [["text": "General"]]])
            case 2:
                if mode == "missing" { return .ok() }
                return .ok(["settled": mode != "moving", "screen_changed": false])
            default:
                return .ok(["settled": true, "outcome": "verified", "texts": [["text": "About"]]])
            }
        }
        #expect(calls == [.open(names: ["Settings"]), .tap(labels: ["General"]), .see(labels: ["About"])])
        #expect(message.hasPrefix("Finished"))
    }

    @Test func restoredSettingsRequiresFreshConfirmation() async throws {
        var calls: [MusePlan.Step] = []
        let message = try await example.run(progress: { _ in }) { plan in
            #expect(plan.exactLabels)
            calls += plan.steps
            return .ok(["settled": true, "screen_changed": false, "outcome": "verified",
                        "texts": ["General", "About", "Software Update"].map { ["text": $0] }])
        }
        #expect(calls == [.open(names: ["Settings"]), .see(labels: ["About"])])
        #expect(message.hasPrefix("Finished"))
    }

    @Test func existingLabelCannotProveUncertainTap() async throws {
        var calls: [MusePlan.Step] = []
        let message = try await example.run(progress: { _ in }) { plan in
            calls += plan.steps
            return .ok(["settled": true, "screen_changed": calls.count == 1,
                        "texts": ["General", "About", "Software Update available"].map { ["text": $0] }])
        }
        #expect(calls == [.open(names: ["Settings"]), .tap(labels: ["General"])])
        #expect(message.hasPrefix("Stopped"))
    }

    @Test func delayedTapCannotBlindlyContinue() async throws {
        let routine = InkyRoutine(name: "Details", script: "Open Settings\nTap General\nSee About\nTap About\nSee Model")!
        var calls: [MusePlan.Step] = []
        let message = try await routine.run(progress: { _ in }) { plan in
            calls += plan.steps
            if calls.count == 1 {
                return .ok(["settled": true, "screen_changed": true, "texts": [["text": "General"]]])
            }
            if calls.count == 2 { return .ok(["settled": false]) }
            return .ok(["settled": true, "outcome": "not_verified"])
        }
        #expect(calls == [.open(names: ["Settings"]), .tap(labels: ["General"]), .see(labels: ["About"]), .see(labels: ["About"])])
        #expect(message.contains("couldn’t confirm"))
    }

    @Test func confirmationOnlyRetriesObservation() async throws {
        var calls: [MusePlan.Step] = []
        let result = try await example.run(progress: { _ in }) { plan in
            calls += plan.steps
            if calls.count == 3 { return .fail("screen unavailable") }
            return .ok(["settled": true, "screen_changed": true, "outcome": "verified"])
        }
        #expect(result.contains("About"))
        #expect(calls == [.open(names: ["Settings"]), .tap(labels: ["General"]), .see(labels: ["About"]), .see(labels: ["About"])])
    }

    @Test func resumeChecksScreenWithoutReplayingInput() async throws {
        var calls: [MusePlan.Step] = []
        var checkpoint: Int?
        do {
            _ = try await example.run(checkpoint: { checkpoint = $0 }, progress: { _ in }) { plan in
                calls += plan.steps
                if calls.count == 3 { throw CancellationError() }
                return .ok(["settled": true, "screen_changed": true])
            }
        } catch is CancellationError {}
        #expect(checkpoint == 2)
        let message = try await example.run(fromCheck: checkpoint, checkpoint: { checkpoint = $0 }, progress: { _ in }) { plan in
            calls += plan.steps
            return .ok(["settled": true, "outcome": "verified"])
        }
        #expect(message.hasPrefix("Finished"))
        #expect(checkpoint == nil)
        #expect(calls.filter { $0 == .tap(labels: ["General"]) }.count == 1)
        _ = try await example.run(fromCheck: 1, progress: { _ in }) { _ in
            Issue.record("Resumed at an input")
            return .fail("invalid")
        }
    }

    @Test func cancellationStopsRemainingSteps() async throws {
        var count = 0
        do {
            _ = try await example.run(progress: { _ in }) { _ in
                count += 1
                throw CancellationError()
            }
            Issue.record("Cancellation swallowed")
        } catch is CancellationError { #expect(count == 1) }
    }

    @Test func hundredSimulatedRuns() async throws {
        for index in 0..<100 {
            var calls = 0
            let message = try await example.run(progress: { _ in }) { _ in
                calls += 1
                if calls == 2 {
                    switch index % 5 {
                    case 0: return .fail("lost acknowledgement", ["input_sent": true])
                    case 1: return .ok(["settled": false])
                    case 2: return .ok(["settled": true, "screen_changed": false])
                    case 3: return .fail("declined")
                    default: break
                    }
                }
                return .ok(["settled": true, "screen_changed": true, "outcome": "verified"])
            }
            #expect(calls == (index % 5 == 4 ? 3 : 2))
            #expect(message.hasPrefix("Finished") == (index % 5 == 4))
        }
    }
}
