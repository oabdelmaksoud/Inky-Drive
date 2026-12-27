import AppIntents
import Foundation
import Observation

// Handoff survives a cold launch in memory only. Never start sharing later
// from an old shortcut request or resume an explicitly paused session.
@MainActor @Observable final class SkydiveLaunch {
    static let shared = SkydiveLaunch()
    static let tools = SkydiveLaunch()
    private(set) var pending: Date?

    func request() { pending = Date() }
    func consume() -> Bool {
        guard let pending else { return false }
        self.pending = nil
        return (0...10).contains(-pending.timeIntervalSinceNow)
    }
}

struct StartSkydiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Inky"
    static let description = IntentDescription("Open Inky and start sharing your screen and microphone with OpenAI using your sharing preferences.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveLaunch.shared.request()
        return .result()
    }
}

struct InkyToolsIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Inky tools"
    static let description = IntentDescription("Open routines and local checks while Inky is idle.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult {
        SkydiveLaunch.tools.request()
        return .result()
    }
}

struct SkydiveShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: InkyToolsIntent(), phrases: [
            "Open \(.applicationName) tools"
        ], shortTitle: "Inky tools", systemImageName: "square.stack.3d.up")
        AppShortcut(intent: StartSkydiveIntent(), phrases: [
            "Start \(.applicationName)",
            "Start a session in \(.applicationName)"
        ], shortTitle: "Start Inky", systemImageName: "waveform")
    }
}
