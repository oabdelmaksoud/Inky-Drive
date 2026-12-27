import AVFAudio
import Combine
import MuseLink
import Network
import NetworkExtension
import Speech
import SwiftUI

/// Local observations only. Do not start a VPN, refresh tokens or download speech assets.
struct InkyPreflight: View {
    let model: ProbeModel
    @Environment(\.scenePhase) private var phase
    @AppStorage(Assistant.key) private var assistant = Assistant.chatGPT
    @AppStorage(PhoneSetupRecovery.key) private var recovery = PhoneSetupRecovery.none
    @State private var account = "Checking"
    @State private var voice = "Checking"
    @State private var speech = ""
    @State private var path = "Checking"
    @State private var vpn = "Checking"
    @State private var heat = "Checking"
    @State private var battery: String?

    var body: some View {
        Section {
            LabeledContent(assistant == .cloud ? CloudSettings.providerName : assistant == .apple ? "On this iPhone" : assistant.name, value: account)
            LabeledContent("Microphone", value: voice)
            if !speech.isEmpty { LabeledContent("Local speech", value: speech) }
            LabeledContent("Phone pairing", value: pairing)
            if recovery != .none && !model.phoneReady { Text(recovery.guidance).font(.footnote) }
            LabeledContent("Inky VPN", value: vpn)
            if assistant == .chatGPT && model.possibleVPNConflict { Text(model.vpnRecoveryHint).font(.footnote) }
            LabeledContent("Network", value: path)
            LabeledContent("Temperature", value: heat)
            if let battery { LabeledContent("Battery", value: battery) }
            Button("Refresh checks", systemImage: "arrow.clockwise") { refresh() }
        } header: {
            Text("Before sharing")
        } footer: {
            Text("These checks stay on your iPhone. Start sharing checks live provider access, screen and touch.")
        }
        .task(id: phase) {
            guard phase == .active else { return }
            refresh()
            let monitor = NWPathMonitor()
            defer { monitor.cancel() }
            for await route in monitor {
                guard !Task.isCancelled else { break }
                if route.status != .satisfied { path = "Check Wi-Fi or cellular" }
                else if route.usesInterfaceType(.wifi) { path = "Wi-Fi" }
                else if route.usesInterfaceType(.cellular) { path = "Cellular" }
                else { path = "Route available" }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NEVPNStatusDidChange)
            .receive(on: DispatchQueue.main)) { _ in readVPN() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in readDevice() }
    }

    private var pairing: String {
        if model.phoneReady { return "Connected" }
        if model.pairing { return "Pairing…" }
        if recovery == .pairAgain { return "Pair again" }
        if !model.initialized { return "Checking" }
        return model.devices.contains(where: { $0.pairingState == .paired }) ? "Saved" : "Open Phone setup"
    }

    private func refresh() {
        switch assistant {
        case .chatGPT:
            if let session = SessionVault().read() {
                account = session.skydiveAccessDenied == true ? "Check access again" : "Sign-in saved"
            } else { account = "Sign in on Home" }
        case .muse: account = MuseLink().paired ? "Pairing saved" : "Connect Muse on Home"
        case .cloud: account = CloudSettings.ready ? "Configured" : "Choose a model and add a key"
        case .apple: account = AppleAssistant.obstacle ?? "Model available"
        }
        switch AVAudioApplication.shared.recordPermission {
        case .granted: voice = "Allowed"
        case .denied: voice = "Enable in Settings → Apps → Inky"
        default: voice = "Allow when starting"
        }
        // The wand uses SpeechTranscriber, not SFSpeechRecognizer authorization.
        speech = assistant == .apple || assistant == .cloud
            ? (SpeechTranscriber.isAvailable ? "Supported" : "Unavailable · try ChatGPT or Muse") : ""
        readVPN()
        readDevice()
    }

    private func readVPN() {
        let tunnel = model.localConnection
        guard tunnel.hasEmbeddedProvider else { vpn = "Missing from this build"; return }
        guard !tunnel.usingExistingRoute else { vpn = "Another route in use"; return }
        switch tunnel.status {
        case .connected: vpn = "Connected"
        case .connecting, .reasserting: vpn = "Connecting"
        case .disconnecting: vpn = "Disconnecting"
        case .disconnected: vpn = "Idle · start sharing to connect"
        default: vpn = "Check at startup"
        }
    }

    private func readDevice() {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: heat = "Normal"
        case .fair: heat = "Warm"
        case .serious, .critical: heat = "Let the phone cool before sharing"
        @unknown default: heat = "Unknown"
        }
        let device = UIDevice.current
        let monitoring = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        defer { device.isBatteryMonitoringEnabled = monitoring }
        let level = device.batteryLevel
        battery = level >= 0 ? level.formatted(.percent.precision(.fractionLength(0))) : nil
    }
}
