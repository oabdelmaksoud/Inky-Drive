import SwiftUI

/// Who controls the phone. The choice is remembered.
enum Assistant: String, CaseIterable, Identifiable {
    // Keep the saved Apple selection when upgrading to Automatic Mode.
    case chatGPT, muse, apple, cloud

    static let automaticSharingKey = "skymuse.automatic.sharing"
    static let automaticDisclosure = "Apple handles simple commands on this iPhone. With Muse enabled, other speech picked up by the microphone and your entire screen, including notifications, may be sent to your paired Muse. Muse can control your phone and may save the conversation in its inbox."

    static let wandKey = "skymuse.automatic.lastAssistant"
    static let key = "skymuse.assistant"
    static var current: Assistant {
        UserDefaults.standard.string(forKey: key).flatMap(Assistant.init) ?? .chatGPT
    }

    var id: String { rawValue }
    var name: String {
        switch self {
        case .chatGPT: "ChatGPT"
        case .muse: "Muse"
        case .apple, .cloud: "Automatic Mode"
        }
    }
    var recipient: String {
        switch self {
        case .chatGPT: "OpenAI"
        case .muse: "Muse"
        case .cloud: CloudSettings.providerName
        case .apple: "Apple Intelligence on this iPhone and, with your permission, Muse"
        }
    }
    @MainActor var replies: AssistantReplies { self == .cloud ? .cloud : self == .apple ? .apple : .muse }
}

/// Shown only while no session runs, so a session never changes hands.
struct AssistantSwitch: View {
    @AppStorage(Assistant.key) private var assistant = Assistant.chatGPT

    @AppStorage(Assistant.wandKey) private var wand = Assistant.apple

    @AppStorage(Assistant.automaticSharingKey) private var allowsMuse = false
    @Binding var editingModels: Bool
    @State private var showingModels = false
    @State private var pendingMode: Assistant?

    private var routeName: String {
        assistant == .cloud ? CloudSettings.activeModelLabel : (allowsMuse ? "iPhone + Muse" : "On this iPhone")
    }

    private func choose(_ mode: Assistant) {
        pendingMode = mode
        showingModels = false
    }

    private var selection: Binding<Assistant> {
        Binding(get: { assistant == .cloud ? .apple : assistant }, set: { mode in
            // A saved Cloud selection from before the merge also belongs to the wand.
            if assistant == .apple || assistant == .cloud { wand = assistant }
            assistant = mode == .apple && wand == .cloud ? .cloud : mode
        })
    }

    var body: some View {
        VStack(spacing: 2) {
            modes
            if assistant == .apple || assistant == .cloud {
                modelButton
            }
        }
    }

    private var modelButton: some View {
        Button { editingModels = true; showingModels = true } label: {
            HStack(spacing: 5) {
                Text("Model").foregroundStyle(.secondary)
                Text(verbatim:routeName).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Image(systemName:"chevron.up.chevron.down").font(.caption2.bold())
            }
            .font(.subheadline).frame(maxWidth:300,minHeight:44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("assistant.models")
        .sheet(isPresented:$showingModels, onDismiss: {
            editingModels = false
            guard let mode = pendingMode else { return }
            pendingMode = nil
            allowsMuse = false
            wand = mode
            assistant = mode
        }) {
            NavigationStack {
                Form {
                    Section {
                        Button { choose(.apple) } label: {
                            HStack {
                                Label("On this iPhone", systemImage:"iphone")
                                Spacer()
                                if assistant == .apple && !allowsMuse { Image(systemName:"checkmark") }
                            }
                        }
                    } header: { Text("Automatic Mode") } footer: {
                        Text("Keep requests on this iPhone using Apple Intelligence.")
                    }
                    CloudSettings(useProvider: { choose(.cloud) }, removedProvider: {
                        wand = .apple
                        if assistant == .cloud { choose(.apple) }
                    })
                }
                .navigationTitle("Choose a model")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement:.cancellationAction) {
                        Button("Close") { showingModels = false }
                    }
                }
            }
        }
    }

    private var modes: some View {
        Picker("Assistant", selection: selection) {
            ForEach([Assistant.chatGPT, .muse, .apple]) { mode in
                if mode == .apple {
                    Image(systemName: "wand.and.stars")
                        .accessibilityLabel(Text(mode.name))
                        .accessibilityIdentifier("assistant.automatic")
                        .tag(mode)
                } else {
                    Text(mode.name).tag(mode)
                }
            }
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 300)
        .accessibilityIdentifier("assistant.switch")
    }
}

/// All modes use the same paired phone connection, so it lives above them.
struct AssistantHome: View {
    @AppStorage(Assistant.key) private var assistant = Assistant.chatGPT
    @State private var model = ProbeModel()

    #if DEBUG
    @State private var checkingPermission = ProcessInfo.processInfo.arguments.contains("--check-skymuse-permission")
    @State private var checkingSharingIsland = ProcessInfo.processInfo.arguments.contains("--check-skymuse-sharing-island")
    @State private var checkingFree = ProcessInfo.processInfo.arguments.contains("--check-skymuse-free")
    @State private var checkingFreeSharing = ProcessInfo.processInfo.arguments.contains("--check-skymuse-free-sharing")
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
        if checkingPermission {
            CloudSettings.checkPermissionView()
                .task {
                    do { try await Task.sleep(for: .seconds(12)) } catch { return }
                    checkingPermission = false
                }
        } else if checkingSharingIsland {
            ProgressView("Checking replies while sharing…")
                .task {
                    await SessionActivity().checkSharingIsland()
                    checkingSharingIsland = false
                }
        } else if checkingFree || checkingFreeSharing {
            ProgressView("Checking OpenRouter free models…")
                .task {
                    await CloudSettings.checkFreeModels(sharing: checkingFreeSharing)
                    checkingFree = false
                    checkingFreeSharing = false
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
        case .chatGPT: GlideHome(model: model).onAppear { model.checksChatGPT = true }
        case .muse: MuseHome(model: model, assistant: .muse).onAppear { model.checksChatGPT = false }
        case .cloud: MuseHome(model: model, assistant: .cloud).onAppear { model.checksChatGPT = false }
        case .apple: MuseHome(model: model, assistant: .apple).onAppear { model.checksChatGPT = false }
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
            GlideHome(model: model).onAppear {
                model.checksChatGPT = true
                StartTrace.note("directcheck ChatGPT home")
            }
        } else if ready {
            MuseHome(model: model, assistant: .cloud)
                .safeAreaInset(edge: .top) {
                    Text("Start sharing to test three Calculator taps with OpenRouter Free.")
                        .font(.footnote).padding(6)
                }
        } else {
            Text(result).padding().task {
                if live, !chatGPT, (try? CloudSettings.freeCheckClient()) == nil {
                    result = "Select OpenRouter Free and allow requests before the live test."
                    StartTrace.note("directcheck free provider unavailable")
                    return
                }
                result = await model.checkDirectWiFi(keepSession: live)
                ready = live && model.readyToStream && !Task.isCancelled
            }
        }
    }
}
#endif
