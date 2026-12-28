import SwiftUI

/// Who controls the phone. A session never changes hands while running.
enum Assistant: String, CaseIterable, Identifiable {
    case chatGPT, muse

    static let key = "skymuse.assistant"
    static var current: Assistant {
        UserDefaults.standard.string(forKey: key).flatMap(Assistant.init) ?? .chatGPT
    }

    // A shortcut must not resume sharing with a different recipient after an upgrade.
    static func migrateSelection(in defaults: UserDefaults = .standard) {
        guard let saved = defaults.string(forKey: key), Assistant(rawValue: saved) == nil else { return }
        defaults.removeObject(forKey: "glide.sawSharingGuide")
        defaults.set(Assistant.chatGPT.rawValue, forKey: key)
    }

    var id: String { rawValue }
    var name: String { self == .chatGPT ? "ChatGPT" : "Muse" }
    var recipient: String { self == .chatGPT ? "OpenAI" : "Muse" }
    @MainActor var replies: AssistantReplies { .muse }
}

struct AssistantSwitch: View {
    @AppStorage(Assistant.key) private var assistant = Assistant.chatGPT

    var body: some View {
        Picker("Assistant", selection: $assistant) {
            ForEach(Assistant.allCases) { mode in
                Text(mode.name).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 360)
        .accessibilityIdentifier("assistant.switch")
    }
}

/// All modes use the same paired phone connection, so it lives above them.
struct AssistantHome: View {
    @AppStorage(Assistant.key) private var assistant = Assistant.chatGPT
    @State private var model = ProbeModel()
    // The launch belongs to the app, not each reconstructed assistant tab.
    @State private var arrivalFinished = false

    #if DEBUG
    @State private var checkingSharingIsland = ProcessInfo.processInfo.arguments.contains("--check-skymuse-sharing-island")
    @State private var checkingDrawing = ProcessInfo.processInfo.arguments.contains("--check-skymuse-drawing")
    @State private var checkingIsland = ProcessInfo.processInfo.arguments.contains("--check-skymuse-island")
    @State private var checking = ProcessInfo.processInfo.arguments.contains("--check-skymuse-connection")
    #endif

    var body: some View {
        #if DEBUG && SKYMUSE_WG_CHECK
        if ProcessInfo.processInfo.arguments.contains("--check-wifi-live") {
            DirectWiFiCheck(model: model, live: true)
        } else if ProcessInfo.processInfo.arguments.contains("--check-direct-wifi") {
            DirectWiFiCheck(model: model)
        } else if ProcessInfo.processInfo.arguments.contains("--check-skymuse-wireguard") {
            WireGuardCheck()
        } else { selectedView }
        #else
        selectedView
        #endif
    }

    @ViewBuilder private var selectedView: some View {
        #if DEBUG
        if checkingSharingIsland {
            ProgressView("Checking replies while sharing…")
                .task {
                    await SessionActivity().checkSharingIsland()
                    checkingSharingIsland = false
                }
        } else if checkingDrawing {
            DrawingCheck { checkingDrawing = false }
        } else if checkingIsland {
            ProgressView("Checking the Dynamic Island…")
                .task {
                    await SessionActivity().checkPreview()
                    checkingIsland = false
                }
        } else if checking {
            ProgressView("Checking this iPhone’s saved connection…")
                .task {
                    await model.checkSavedConnection()
                    checking = false
                }
        } else { home }
        #else
        home
        #endif
    }

    @ViewBuilder private var home: some View {
        switch assistant {
        case .chatGPT:
            GlideHome(model: model, arrivalFinished: $arrivalFinished)
                .onAppear { model.checksChatGPT = true }
        case .muse:
            MuseHome(model: model, assistant: .muse).onAppear {
                arrivalFinished = true
                model.checksChatGPT = false
            }
        }
    }
}

#if DEBUG && SKYMUSE_WG_CHECK
private struct DirectWiFiCheck: View {
    let model: ProbeModel
    var live = false
    private var chatGPT: Bool { live && ProcessInfo.processInfo.arguments.contains("--wifi-chatgpt") }
    @State private var ready = false
    @State private var result = "Checking this iPhone over Wi-Fi…"
    var body: some View {
        if ready && chatGPT {
            GlideHome(model: model, arrivalFinished: .constant(true)).onAppear {
                model.checksChatGPT = true
                StartTrace.note("directcheck ChatGPT home")
            }
        } else if ready {
            MuseHome(model: model, assistant: .muse)
        } else {
            Text(result).padding().task {
                result = await model.checkDirectWiFi(keepSession: live)
                ready = live && model.readyToStream && !Task.isCancelled
            }
        }
    }
}
#endif
