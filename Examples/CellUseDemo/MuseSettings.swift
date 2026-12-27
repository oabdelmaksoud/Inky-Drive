import MuseLink
import SwiftUI

/// The settings of Muse and Automatic Mode, laid out like ChatGPT's.
struct MuseSettings: View {
    let model: ProbeModel
    @Bindable var live: MuseLive
    let phoneReady: Bool
    let chooseAssistant: (Assistant) -> Void
    /// Pairing replaces this sheet with its own.
    let pairAgain: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var destination: Destination?
    @State private var configuringCloud = false
    @State private var confirmMuse = false
    @State private var confirmPairing = false
    @State private var confirmForget = false
    @AppStorage(Assistant.automaticSharingKey) private var allowsMuse = false

    private enum Destination: String, Identifiable {
        case phone, tapCheck
        var id: String { rawValue }
    }

    private var name: String { live.assistant.name }
    private var isAutomatic: Bool { live.assistant == .apple || live.assistant == .cloud }
    private var isActive: Bool { live.phase != .off }

    private enum DestinationForRequest: String, CaseIterable {
        case phone = "iPhone", muse = "Muse", cloud = "Cloud"
    }

    private var currentChoice: DestinationForRequest {
        if live.assistant == .cloud { return .cloud }
        return allowsMuse && live.link.paired ? .muse : .phone
    }

    private var selection: Binding<DestinationForRequest> {
        Binding(get: { configuringCloud ? .cloud : currentChoice }, set: { choice in
            guard !isActive else { return }
            configuringCloud = choice == .cloud
            if choice == .cloud { return }
            if choice == .muse {
                if !live.link.paired { confirmPairing = true }
                else if currentChoice != .muse { confirmMuse = true }
                return
            }
            allowsMuse = false
            if live.assistant == .cloud { chooseAssistant(.apple) }
        })
    }

    @ViewBuilder private var automaticOptions: some View {
        Section {
            Picker("Complex requests", selection: selection) {
                ForEach(DestinationForRequest.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).disabled(isActive)
            .accessibilityIdentifier("automatic.route")
            .alert("Pair Muse first?", isPresented: $confirmPairing) {
                Button("Pair Muse") {
                    guard !isActive else { return }
                    pairAgain()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                let current = currentChoice == .cloud ? "Cloud" : "iPhone only"
                Text("Your current choice (\(current)) stays selected after pairing. To switch, return to Settings → Complex requests, select Muse and tap Allow Muse.")
            }
            .alert("Allow Muse for complex requests?", isPresented: $confirmMuse) {
                Button("Allow Muse") {
                    guard !isActive, live.link.paired else { return }
                    allowsMuse = true
                    if live.assistant == .cloud { chooseAssistant(.apple) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text(Assistant.automaticDisclosure) }
            switch currentChoice {
            case .phone where configuringCloud:
                Label("Cloud setup pending · Currently iPhone only", systemImage: "iphone")
            case .muse where configuringCloud:
                Label("Cloud setup pending · Currently using Muse", systemImage: "link")
            case .phone:
                Label(AppleAssistant.obstacle ?? "On this iPhone only", systemImage: AppleAssistant.obstacle == nil ? "iphone" : "exclamationmark.triangle")
            case .muse:
                Label("Using paired Muse", systemImage: "link")
            case .cloud:
                Label(CloudSettings.ready ? "Using " + CloudSettings.providerName : "Choose a provider",
                      systemImage: "cloud")
            }
        } header: {
            Text("Complex requests")
        } footer: {
            if configuringCloud || currentChoice == .cloud {
                Text("Simple commands run on this iPhone. Save a provider below to use it for complex requests. Select iPhone to keep requests on this device.")
            } else {
                Text(Assistant.automaticDisclosure)
            }
        }
        if configuringCloud || currentChoice == .cloud {
            CloudSettings(useProvider: {
                allowsMuse = false
                chooseAssistant(.cloud)
            }, removedProvider: {
                if live.assistant == .cloud {
                    allowsMuse = false
                    chooseAssistant(.apple)
                }
            })
            .disabled(isActive)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if live.phase == .live {
                    Section {
                        Label(live.isPaused ? "Paused. \(name) can’t hear you or see your screen." : live.assistant == .cloud ? CloudSettings.disclosure : isAutomatic ? (allowsMuse && live.link.paired ? "Automatic Mode · Muse enabled" : "On this iPhone only") : "Sharing screen and microphone with Muse",
                              systemImage: "dot.radiowaves.left.and.right")
                    }
                }
                if isAutomatic {
                    automaticOptions
                } else {
                    Section {
                        MuseStylePicker(talk: live.talk)
                    } header: {
                        Text("How Muse answers")
                    } footer: {
                        Text(live.talk.style.explanation)
                    }
                }
                if let voice = live.talk.appleVoice {
                    Section {
                        SpeakRepliesSwitch(speech: voice)
                            .onChange(of: voice.enabled) { _, enabled in
                                if enabled, live.talk.phase != .off { voice.begin() }
                            }
                    } footer: {
                        Text("Inky reads replies aloud on this iPhone. The voice may need a one-time download. Longer replies stay available in text.")
                    }
                }
                if !configuringCloud || currentChoice == .cloud {
                    ApprovalPreference(live: live) { provider, enabled, transactions in
                        Section {
                            if let provider {
                                TransactionToggle(allowAll: enabled.wrappedValue, guided: live.autonomy == .guided, allowed: transactions)
                                    .disabled(isActive || (live.assistant == .muse && !live.link.paired))
                                    .accessibilityIdentifier("muse.allowTransactions")
                                Toggle("Auto-approve all " + provider + " actions", isOn: enabled)
                                    .disabled(isActive || (live.assistant == .muse && !live.link.paired))
                                    .accessibilityIdentifier("muse.autoApproveAll")
                            }
                            if !enabled.wrappedValue {
                                Picker("Approval mode", selection: $live.autonomy) {
                                    ForEach(ActionAutonomy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }
                                .disabled(isActive)
                                .accessibilityIdentifier("muse.autonomy")
                            }
                        } header: {
                            Text("Protection")
                        } footer: {
                            if let provider {
                                Text("In Balanced or Hands-free mode, the first switch allows recognized Send, Buy and Delete buttons without asking. Auto-approve all also lets \(provider) tap unlabeled controls and perform other protected actions. Stop sharing to change these settings.")
                            }
                            if !enabled.wrappedValue {
                                Text("Guided asks every time. Balanced allows navigation and Hands-free also allows routine edits. Other detected protected actions require approval. Open Inky to review each request, then return to the same screen. Detection can miss icons or unfamiliar labels.")
                            }
                        }
                    }
                }
                Section {
                    Button { destination = .phone } label: {
                        SettingLabel(title: "Phone control", icon: "iphone", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain).disabled(isActive)
                    if live.link.paired, live.assistant == .muse {
                        Button(action: pairAgain) {
                            SettingLabel(title: "Pair Muse again", icon: "link", color: .indigo, disclosure: true)
                        }
                        .buttonStyle(.plain).disabled(isActive)
                    }
                } header: {
                    Text("General")
                } footer: {
                    if isActive { Text("Stop the session to use phone control, or run device tests.") }
                }
                Section {
                    NavigationLink { SessionNotifications() } label: {
                        SettingLabel(title: "Notifications", icon: "bell.fill", color: .red)
                    }
                    NavigationLink { OfflineShortcutGuide() } label: {
                        SettingLabel(title: "Start without Wi-Fi", icon: "airplane", color: .orange)
                    }
                    NavigationLink { MicrophoneCheck() } label: {
                        SettingLabel(title: "Test microphone", icon: "mic.fill", color: .pink)
                    }
                    .disabled(isActive)
                    Button { destination = .tapCheck } label: {
                        SettingLabel(title: "Test phone control", icon: "iphone.gen3.radiowaves.left.and.right", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain).disabled(isActive || !phoneReady)
                    NavigationLink { AppleTestView(live: live) } label: {
                        SettingLabel(title: "Test Apple Intelligence", icon: "apple.intelligence", color: .purple)
                    }
                    .accessibilityIdentifier("apple.test")
                    NavigationLink { ScreenReadTestView(live: live) } label: {
                        SettingLabel(title: "Test screen reading", icon: "rectangle.and.text.magnifyingglass", color: .teal)
                    }
                    .accessibilityIdentifier("screenread.test")
                } header: {
                    Text("Device checks")
                } footer: {
                    Text("Test screen capture and one tap inside Inky over the local VPN. No session is started.")
                }
                if live.link.paired, live.assistant == .muse {
                    Section {
                        Button("Forget Muse", role: .destructive) { confirmForget = true }
                            .disabled(isActive).accessibilityIdentifier("muse.forget")
                    }
                }
                Section {
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
                    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
                    VStack(spacing: 5) {
                        HStack(spacing: 6) {
                            Image("SkydiveMark").resizable().frame(width: 18, height: 18)
                            Text("Inky").fontWeight(.semibold)
                        }
                        .frame(minHeight: 44)
                        Text("Version \(version) · Build \(build)")
                        Text("An unofficial client for personal use.")
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
            }
            .settingsBackground()
            .navigationTitle("Settings")
            .toolbar { Button("Done") { dismiss() } }
            .sheet(item: $destination) { item in
                switch item {
                case .phone: NavigationStack { PhoneSetup(model: model) }
                case .tapCheck: PhoneTapCheck(model: model)
                }
            }
            .alert("Forget this Muse pairing?", isPresented: $confirmForget) {
                Button("Forget and disconnect", role: .destructive) { live.link.forget() }
                Button("Keep Muse", role: .cancel) {}
            } message: {
                Text("Muse will stop working here until you pair it again with a computer or another phone. This also deletes Muse’s saved replies. To end a session, use Stop instead.")
            }
        }
        .multilineTextAlignment(.leading)
    }
}

struct MuseStylePicker: View {
    @Bindable var talk: MuseTalk

    var body: some View {
        Picker("How Muse answers", selection: $talk.style) {
            ForEach(MuseStyle.allCases) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented).accessibilityIdentifier("muse.style")
    }
}

struct HomeTransactionControl: View {
    @Binding var allowed: Bool
    let detail: String
    var locked = false
    let openSettings: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: openSettings) {
                Image(systemName: "checkmark.shield")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Protection settings")
            Toggle(isOn: $allowed) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Allow sending, buying and deleting").font(.subheadline.weight(.medium))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.switch)
            .disabled(locked)
            .accessibilityIdentifier("home.allowTransactions")
        }
        .frame(maxWidth: 340)
        .padding(.top, 12)
    }
}

struct TransactionToggle: View {
    let allowAll: Bool
    let guided: Bool
    @Binding var allowed: Bool

    var body: some View {
        Toggle(isOn: allowAll || guided ? .constant(allowAll) : $allowed) {
            Text("Allow sending, buying and deleting")
            if allowAll {
                Text("Included in automatic approval of all actions.")
            } else if guided {
                Text("Guided always asks. Your saved choice resumes in Balanced or Hands-free.")
            }
        }
        .disabled(allowAll || guided)
    }
}

/// Keep both the notice and the settings switch bound to the same provider.
struct ApprovalPreference<Content: View>: View {
    let live: MuseLive
    @ViewBuilder let content: (String?, Binding<Bool>, Binding<Bool>) -> Content
    @AppStorage("skymuse.cloud.provider") private var provider = ""
    @AppStorage(Assistant.automaticSharingKey) private var allowsMuse = false

    private var route: ActionApprovalRoute? {
        switch live.assistant {
        case .muse: .muse
        case .apple: allowsMuse ? (live.link.paired ? .iphoneWithMuse : nil) : .iphone
        case .cloud: CloudProvider(rawValue: provider).map(ActionApprovalRoute.cloud)
        case .chatGPT: nil
        }
    }

    var body: some View {
        if let route {
            let name = switch route {
            case .muse: "Muse"
            case .iphone: "iPhone"
            case .iphoneWithMuse: "iPhone + Muse"
            case .cloud(let provider): provider.rawValue
            }
            if live.phase != .off {
                content(name, .constant(live.sessionAutoApproval), .constant(live.sessionTransactionApproval))
            } else {
                StoredPreference(key: route.key, name: name, muse: live.assistant == .muse ? live : nil, content: content)
                    .id(route.key)
            }
        } else {
            content(nil, .constant(false), .constant(false))
        }
    }

    private struct StoredPreference: View {
        @AppStorage var enabled: Bool
        @AppStorage var transactions: Bool
        let muse: MuseLive?
        let name: String
        let content: (String?, Binding<Bool>, Binding<Bool>) -> Content

        init(key: String, name: String, muse: MuseLive?, content: @escaping (String?, Binding<Bool>, Binding<Bool>) -> Content) {
            _enabled = AppStorage(wrappedValue: false, key)
            _transactions = AppStorage(wrappedValue: false, TransactionPermission.key(for: key))
            self.muse = muse
            self.name = name
            self.content = content
        }

        var body: some View {
            if let muse {
                content(name, Binding(get: { muse.autoApproveAll }, set: { muse.setAutoApproval($0) }), $transactions)
            } else {
                content(name, $enabled, $transactions)
            }
        }
    }
}
