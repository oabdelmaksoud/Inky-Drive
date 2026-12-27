import AppIntents
import MuseLink
import SwiftUI

struct ConnectSkyMuseVPNOfflineIntent: AppIntent {
    static let title: LocalizedStringResource = "Connect Inky Offline (Built-in VPN)"
    static let description = IntentDescription("Connects phone control while the iPhone is offline, then starts the assistant chosen in Inky once you’re back online. Put it between “Turn Cellular Data Off” and “Turn Cellular Data On”.")
    static var supportedModes: IntentModes { .foreground(.immediate) }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    /// Never fails: an error would end the shortcut and leave cellular data off.
    @MainActor func perform() async throws -> some IntentResult {
        let finished = await OfflineLaunch.shared.waitForConnection()
        StartTrace.note(finished ? "shortcut goes on" : "shortcut gave up waiting")
        return .result()
    }
}

extension CellularStartup {
    /// Called synchronously on entering the guide, never by a view task or foreground event.
    @MainActor static func runCellularShortcutIfEnabled(onTimeout: @escaping () -> Void) {
        guard isFrontmost, let url = URL(string: "shortcuts://run-shortcut?name=SkyMuse%20Cellular%20VPN"),
              let deadline = OfflineLaunch.shared.beginAutomaticRun(onTimeout: onTimeout) else { return }
        StartTrace.note("opening cellular shortcut")
        UIApplication.shared.open(url, options: [:]) { opened in
            if !opened {
                OfflineLaunch.shared.cancelAutomaticRun(matching: deadline)
                StartTrace.note("cellular shortcut unavailable")
            }
        }
    }

    /// Watches the network while the guide is open and goes on by itself. A prepared connection isn't held for
    /// someone who walked away.
    @MainActor static func watch(_ step: CellularStartup, goesOn: Bool, isFree: () -> Bool,
                                 proceed: () -> Void, giveUp: () -> Void) async {
        let deadline = ContinuousClock.now + .seconds(90)
        var auto = OfflineAutoStart(step == .resume ? .start : .connect)
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            if step == .resume, isFree(), ContinuousClock.now >= deadline { giveUp(); return }
            guard goesOn, isFree() else { continue }
            let network: OfflineAutoStart.Network = switch await Path.sample() {
            case .wifi: step.accepts(.wifi) ? .wifi : .unknown
            case .cellular: .cellular
            case .offline: .offline
            case .unknown: .unknown
            }
            guard !Task.isCancelled else { return }
            if auto.sees(network), isFree() { proceed() }
        }
    }
}

/// How to make the shortcut. An app can't add one with these system actions itself.
struct OfflineShortcutGuide: View {
    @Environment(\.openURL) private var openURL
    @AppStorage(OfflineLaunch.automaticKey) private var automatic = false
    private var signedShortcut: URL? {
        // Each signed shortcut targets one app, even when both copies have the same name.
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return Bundle.main.url(forResource: "SkyMuse Cellular VPN", withExtension: "shortcut",
                               subdirectory: "cellular/\(id)")
    }

    private let steps = [
        "In Shortcuts, tap + and name the new shortcut exactly “SkyMuse Cellular VPN”.",
        "Start with “Set Cellular Data” set to Off.",
        "Add “Connect Inky Offline (Built-in VPN)”.",
        "Finish with “Set Cellular Data” set to On.",
    ]

    @ViewBuilder private var manualSetup: some View {
        ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
            Label { Text(step) } icon: { Text("\(index + 1)").bold().monospacedDigit() }
        }
        Button("Open Shortcuts") {
            if let url = URL(string: "shortcuts://") { openURL(url) }
        }
    }

    var body: some View {
        List {
            if let signedShortcut {
                Section {
                    ShareLink("Save SkyMuse Cellular VPN", item: signedShortcut)
                } header: {
                    Text("Set up once")
                } footer: {
                    Text("Choose Save to Files, then On My iPhone. Tap the saved file in Files and add it in Shortcuts. Add “SkyMuse Cellular VPN” even if you already have “SkyMuse Cellular”.")
                }
                Section {
                    DisclosureGroup("Set up manually") { manualSetup }
                }
            } else {
                Section("Set up the shortcut") { manualSetup }
            }
            Section("Before you run it") {
                Text("Turn Wi-Fi off in Settings and leave Cellular Data on. The shortcut briefly turns data off, so wait until any calls have ended.")
                Text("If the shortcut stops early, turn Cellular Data back on in Control Center.")
            }
            Section {
                Toggle("Run SkyMuse Cellular VPN automatically", isOn: $automatic)
            } footer: {
                Text("Enable this after setup to run the shortcut when Inky can’t connect over cellular.")
            }
            Section("Using it") {
                Text("Run “SkyMuse Cellular VPN” with Wi-Fi off. Approve screen sharing in Inky when prompted.")
            }
        }
        .navigationTitle("One-tap start").navigationBarTitleDisplayMode(.inline)
    }
}
