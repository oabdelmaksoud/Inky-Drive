import MuseLink
import SwiftUI

/// Muse pairing, voice, and phone controls.
struct MuseSettings: View {
    let model: ProbeModel
    @Bindable var live: MuseLive
    let phoneReady: Bool
    /// Pairing replaces this sheet with its own.
    let pairAgain: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var destination: Destination?
    @State private var confirmForget = false

    private enum Destination: String, Identifiable {
        case phone, tapCheck
        var id: String { rawValue }
    }

    private var name: String { live.assistant.name }
    private var isActive: Bool { live.phase != .off }

    private var sessionStatus: String {
        if live.isPaused { return "Paused. \(name) can’t hear you or see your screen." }
        return "Sharing screen and microphone with \(name)"
    }

    var body: some View {
        NavigationStack {
            Form {
                if live.phase == .live {
                    Section {
                        Label(sessionStatus, systemImage: "dot.radiowaves.left.and.right")
                    }
                }
                Section {
                    MuseStylePicker(talk: live.talk)
                } header: {
                    Text("How Muse answers")
                } footer: {
                    Text(live.talk.style.explanation)
                }
                ListeningTimeoutSection(active: isActive)
                ApprovalPreference(live: live) { enabled, transactions, extreme in
                    Section {
                        TransactionToggle(allowAll: enabled.wrappedValue, guided: live.autonomy == .guided, allowed: transactions)
                            .disabled(isActive || !live.link.paired)
                            .accessibilityIdentifier("muse.allowTransactions")
                        ExtremeToggle(extreme: extreme, allowed: enabled.wrappedValue || transactions.wrappedValue,
                                      guided: live.autonomy == .guided)
                            .disabled(isActive || !live.link.paired)
                            .accessibilityIdentifier("muse.extreme")
                        Toggle("Auto-approve all Muse actions", isOn: enabled)
                            .disabled(isActive || !live.link.paired)
                            .accessibilityIdentifier("muse.autoApproveAll")
                        if !enabled.wrappedValue || live.autonomy == .guided {
                            Picker("Approval mode", selection: $live.autonomy) {
                                ForEach(ActionAutonomy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            .disabled(isActive)
                            .accessibilityIdentifier("muse.autonomy")
                        }
                    } header: {
                        Text("Protection")
                    } footer: {
                        Text("Allow covers recognized Send, Buy and Delete buttons, including a verified Send icon beside a new draft. Extreme adds typing, Return, longer plans and more recognized actions such as submitting forms. Auto-approve all also permits unlabeled taps and other protected actions. Stop sharing to change settings.")
                        if !enabled.wrappedValue {
                            Text("Guided asks every time and turns off Extreme. With Extreme off, Balanced allows navigation and Hands-free also allows routine edits. Review requests in Inky. Detection can miss icons or unfamiliar labels.")
                        }
                    }
                }
                Section {
                    Button { destination = .phone } label: {
                        SettingLabel(title: "Phone control", icon: "iphone", color: .blue, disclosure: true)
                    }
                    .buttonStyle(.plain).disabled(isActive)
                    if live.assistant == .muse, live.link.paired {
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
                    NavigationLink { ScreenReadTestView(live: live) } label: {
                        SettingLabel(title: "Test screen reading", icon: "rectangle.and.text.magnifyingglass", color: .teal)
                    }
                    .accessibilityIdentifier("screenread.test")
                } header: {
                    Text("Device checks")
                } footer: {
                    Text("Test screen capture and one tap inside Inky over the local VPN. No session is started.")
                }
                if live.assistant == .muse, live.link.paired {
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

extension Binding where Value == Bool {
    func clearingExtreme(_ extreme: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { wrappedValue }, set: { value in
            if !value { extreme.wrappedValue = false }
            wrappedValue = value
        })
    }
}

struct ExtremeToggle: View {
    @Binding var extreme: Bool
    let allowed: Bool
    var guided = false

    var body: some View {
        Toggle(isOn: allowed && !guided ? $extreme : .constant(false)) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Extreme").font(.subheadline.weight(.medium))
                Text(guided ? "Choose Balanced or Hands-free first." :
                     allowed ? "More actions can run without asking." : "Turn on Allow first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.switch)
        .tint(.orange)
        .disabled(!allowed || guided)
    }
}

struct HomeTransactionControl: View {
    @Binding var allowed: Bool
    @Binding var extreme: Bool
    let detail: String
    var locked = false
    var guided = false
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
        ExtremeToggle(extreme: $extreme, allowed: allowed, guided: guided)
            .accessibilityIdentifier("home.extreme")
            .padding(.leading, 48)
            .frame(maxWidth: 340)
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

/// The live controls reflect the permissions captured when the session started.
struct ApprovalPreference<Content: View>: View {
    let live: MuseLive
    @ViewBuilder let content: (Binding<Bool>, Binding<Bool>, Binding<Bool>) -> Content
    @AppStorage(TransactionPermission.key(for: ActionApprovalRoute.muse.key)) private var transactions = false
    @AppStorage(TransactionPermission.extremeKey(for: ActionApprovalRoute.muse.key)) private var extreme = false

    var body: some View {
        if live.phase == .off {
            content(Binding(get: { live.autoApproveAll }, set: { live.setAutoApproval($0) }),
                    $transactions.clearingExtreme($extreme), $extreme)
        } else {
            content(.constant(live.sessionAutoApproval), .constant(live.sessionTransactionApproval),
                    .constant(live.sessionExtremeApproval))
        }
    }
}
