import Network
import NetworkExtension
import SwiftUI
#if os(iOS)
import MuseLink
#endif

// Only an explicit user retry can start local control. Path changes never
// start sharing, reconnect, or alter the owner's radio settings.
enum CellularStartup: Equatable {
    case pause, pauseOfflineOnly, resume

    static let pauseTitle = "Turn on Airplane Mode"
    static let pauseSteps = "In Control Center, turn on Airplane Mode and keep Wi-Fi off. Come back and tap Retry connection while still offline."
    static let pauseNote = "Airplane Mode interrupts calls. You can turn off Cellular Data instead, or join Wi-Fi."
    static let restoreHint = "If you’re still offline, turn off Airplane Mode or turn Cellular Data back on."

    func guidance(wifi: Bool) -> (title: String, steps: String, note: String?) {
        switch self {
        case .pauseOfflineOnly:
            return ("Pause cellular data", "Open Control Center, turn off Cellular Data and keep Wi-Fi off. Return here and wait for Inky to connect.",
                    "Turn Cellular Data back on when phone control is ready, or if you cancel. You can leave Wi-Fi off.")
        case .pause where wifi:
            return ("Retry on Wi-Fi", "Tap Retry connection to check phone control over Wi-Fi.", nil)
        case .pause:
            return (CellularStartup.pauseTitle, CellularStartup.pauseSteps, CellularStartup.pauseNote)
        case .resume:
            let steps = wifi ? "Tap Start sharing when you’re ready."
                : "If you’re offline, turn off Airplane Mode or turn Cellular Data back on. Once online, tap Start sharing."
            return ("Phone control is ready", steps, "Starting a session shares your microphone and entire screen, including visible notifications, with OpenAI.")
        }
    }

    enum Path: Equatable {
        case wifi, cellular, offline, unknown
        var name: String { "\(self)" }

        init(wifi: Bool?, cellular: Bool?) {
            if wifi == true { self = .wifi }
            else if wifi == false, let cellular { self = cellular ? .cellular : .offline }
            else { self = .unknown }
        }

        // A default path can be the local tunnel even without internet.
        // Probe the two underlying interfaces only on the recovery path.
        static func sample() async -> Self {
            let wifi = NWPathMonitor(requiredInterfaceType: .wifi)
            let cell = NWPathMonitor(requiredInterfaceType: .cellular)
            let (stream, sink) = AsyncStream<(Bool, NWPath.Status)>.makeStream()
            wifi.pathUpdateHandler = { sink.yield((true, $0.status)) }
            cell.pathUpdateHandler = { sink.yield((false, $0.status)) }
            let queue = DispatchQueue(label: "skyphone.startup.interfaces")
            wifi.start(queue: queue)
            cell.start(queue: queue)
            let limit = Task {
                try await Task.sleep(for: .seconds(2))
                sink.finish()
            }
            defer { limit.cancel(); wifi.cancel(); cell.cancel(); sink.finish() }
            var w: NWPath.Status?, c: NWPath.Status?
            for await (isWiFi, status) in stream {
                if isWiFi { w = status } else { c = status }
                if let w, let c {
                    func available(_ value: NWPath.Status) -> Bool? {
                        value == .satisfied ? true : value == .unsatisfied ? false : nil
                    }
                    return Self(wifi: available(w), cellular: available(c))
                }
            }
            return .unknown
        }
    }

    /// Asked of the app itself: a view's scenePhase stays what it was when a long-running task began.
    @MainActor static var isFrontmost: Bool { UIApplication.shared.applicationState == .active }

    /// Failures that a start on cellular data produces. A rejected pairing or a denied permission is something else.
    /// `isPhoneFault` says the phone itself refused: locked, Developer Mode off or its developer image missing.
    static func mayBeCellular(_ error: Error, isPhoneFault: Bool) -> Bool {
        if error is GlideReconnectError.SharedFirstFrameTimeout { return !isPhoneFault }
        if let issue = error as? DiscoveryIssue { return issue != .verificationRejected && issue != .localNetworkDenied }
        switch error as? GlideReconnectError {
        case .tunnel, .network: return true
        case .unavailable: return !isPhoneFault
        default: return false
        }
    }

    static func eligible(_ status: String?) -> Bool {
        status == "unreachable" || status == "transport" || status == "timeout"
    }

    static func needsOfflineWiFiRetry(_ issue: DiscoveryIssue?, borrowed: Bool, status: String?) -> Bool {
        issue == .verificationFailed && borrowed && eligible(status)
    }

    func accepts(_ path: Path) -> Bool {
        switch self {
        case .pause: path == .offline || path == .wifi
        case .pauseOfflineOnly: path == .offline
        case .resume: path == .cellular || path == .wifi
        }
    }
}

// The default path may describe a tunnel. Never infer connectivity
// from it alone, schedule a retry or modify a network profile.
struct RouteObservation {
    enum Hint: Equatable { case original, checking, waiting, retry }
    enum Default: Sendable, CaseIterable { case unknown, cellularOnly, wifi, other }
    private(set) var scoped = false
    private(set) var route = Default.unknown
    private var since: Double?
    mutating func update(wifi: Bool? = nil, path: Default? = nil, at now: Double) {
        if let wifi {
            if wifi && !scoped { since = now }
            scoped = wifi
            if !wifi { since = nil }
        }
        if let path { route = path }
    }
    func hint(at now: Double, recovering: Bool = true) -> Hint {
        guard recovering, scoped, let since else { return .original }
        switch route {
        case .wifi: return .retry
        case .cellularOnly: return now - since < 8 ? .checking : .waiting
        case .unknown, .other: return now - since < 1 ? .checking : .waiting
        }
    }
    // After an initial bounded pause, allow explicit retry even if default path
    // never confirms, but without claiming Wi-Fi is ready.
    func canTap(at now: Double, recovering: Bool = true) -> Bool {
        hint(at:now,recovering:recovering) != .checking
    }
}

struct CellularStartupView: View {
    let step: CellularStartup
    let working: Bool
    let message: String
    var progress: CellularProgress?
    @State private var showResumeHelp = false
    /// What starting shares, and with whom. ChatGPT's when not given.
    var consent: String?
    let cancel: () -> Void
    let proceed: () -> Void
    var retryWhileSwitching: (() -> Void)?
    @Environment(\.scenePhase) private var phase
    @State private var route = RouteObservation()
    @State private var observedAt = 0.0
    private var hint: RouteObservation.Hint { route.hint(at:observedAt,recovering:step == .pause) }
    private var wifi: Bool { ready ? route.scoped : hint == .retry }
    private var joining: Bool { hint == .checking || hint == .waiting }
    private var ready: Bool { step == .resume }

    var body: some View {
        if let progress, message.isEmpty, !showResumeHelp, progress.isActive {
            VStack(spacing: 12) {
                ProgressView(ready ? "Waiting for cellular data…" : "Connecting phone control…")
                Button("Cancel", action: cancel).frame(minHeight: 44)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .task(id: step) {
                guard ready else { return }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                showResumeHelp = true
            }
        } else {
            guide
        }
    }

    private var guide: some View {
        let guidance = step.guidance(wifi: wifi)
        return NavigationStack {
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 16) {
                        Spacer(minLength: 16)
                        Image("LaunchBloom").resizable().frame(width:126,height:126)
                            .overlay(alignment:.bottomTrailing) {
                                Image(systemName:ready ? "checkmark.circle.fill" : "antenna.radiowaves.left.and.right")
                                    .font(.title2.bold()).foregroundStyle(ready ? Color.green : Color.blue)
                                    .padding(9).background(.white,in:Circle())
                            }.accessibilityHidden(true)
                        Text(joining ? "Waiting for Wi-Fi" : guidance.title)
                            .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(joining ? "Wait for the Wi-Fi icon, then tap Retry connection." : guidance.steps)
                        if !message.isEmpty && !joining && !(wifi && !ready) {
                            Text(message).font(.callout).foregroundStyle(.secondary)
                        } else if progress == .opening {
                            Text("Couldn’t open SkyMuse Cellular VPN. Check the shortcut or connect manually.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength:16)
                        if !joining, let note = guidance.note {
                            Text(ready ? consent ?? note : note).font(.footnote).foregroundStyle(.secondary)
                        }
                        NavigationLink("Start with one tap next time") { OfflineShortcutGuide() }.font(.footnote)
                        Button(action: {
                            if hint == .waiting && route.route == .cellularOnly, let retryWhileSwitching {
                                retryWhileSwitching()
                            } else { proceed() }
                        }) {
                            Text(working ? "Checking…" : ready ? "Start sharing" : "Retry connection")
                                .font(.headline).frame(maxWidth:.infinity,minHeight:44)
                        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(working || !route.canTap(at: observedAt, recovering: step == .pause))
                    }.multilineTextAlignment(.center).padding(22)
                        .frame(maxWidth:420).frame(maxWidth:.infinity,minHeight:geo.size.height)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .background(LinearGradient(colors:[Color(red:0.87,green:0.93,blue:1),.white],startPoint:.top,endPoint:.bottom).ignoresSafeArea())
            .task(id: phase) {
                guard !Task.isCancelled else { return }
                route = RouteObservation()
                guard phase == .active else { return }
                enum Event: Sendable { case scoped(Bool), network(RouteObservation.Default), tick }
                let wifiMonitor = NWPathMonitor(requiredInterfaceType:.wifi)
                let network = NWPathMonitor()
                let (events, sink) = AsyncStream<Event>.makeStream()
                wifiMonitor.pathUpdateHandler = { sink.yield(.scoped($0.status == .satisfied)) }
                network.pathUpdateHandler = { path in
                    let cell = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.other)
                    let value: RouteObservation.Default = path.status != .satisfied ? .unknown :
                        path.usesInterfaceType(.wifi) ? .wifi : cell ? .cellularOnly : .other
                    sink.yield(.network(value))
                }
                wifiMonitor.start(queue:.main)
                network.start(queue:.main)
                var timer: Task<Void,Never>?
                defer { timer?.cancel(); wifiMonitor.cancel(); network.cancel(); sink.finish() }
                for await event in events {
                    guard !Task.isCancelled else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    switch event {
                    case .network(let value): route.update(path:value,at:now)
                    case .scoped(let value):
                        if value != route.scoped {
                            timer?.cancel()
                            if value {
                                timer = Task {
                                    for delay in [1,7] {
                                        do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                                        sink.yield(.tick)
                                    }
                                }
                            }
                        }
                        route.update(wifi:value,at:now)
                    case .tick: break
                    }
                    observedAt = now
                }
            }
            .navigationTitle("Phone control").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Cancel",action:cancel) } }
        }
    }
}

enum CellularProgress {
    case opening, connecting

    @MainActor var isActive: Bool {
        self == .connecting || OfflineLaunch.shared.awaitingReturn || OfflineLaunch.shared.pending != nil
    }
}

extension CellularStartup {
    @MainActor static func offerWiFiRetry(_ error: Error, model: ProbeModel) async -> Bool {
        guard let id = UserDefaults.standard.string(forKey: "glide.lastPhone") else { return false }
        let status = await model.verification(for: id)?.1
        guard model.localConnection.status == .connected, !model.failedAtPhone,
              id == UserDefaults.standard.string(forKey: "glide.lastPhone") else { return false }
        if let timeout = error as? GlideReconnectError.SharedFirstFrameTimeout {
            // Verification may already have been cleared when the session stopped.
            return timeout.phoneID == id && model.localConnection.usingExistingRoute && (status == nil || status == "succeeded")
        }
        return needsOfflineWiFiRetry(error as? DiscoveryIssue, borrowed: model.localConnection.usingExistingRoute, status: status)
    }
}
