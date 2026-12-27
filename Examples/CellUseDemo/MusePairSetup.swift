import MuseLink
import SafariServices
import SwiftUI

/// Connects Muse once. The Muse app can't find the iPhone that it runs on, so this takes a computer or another phone.
struct MusePairSetup: View {
    let link: MuseLink
    let useCode: () -> Void
    private enum Way { case computer, phone }

    @Environment(\.dismiss) private var dismiss
    @State private var way = Way.computer
    @State private var beacon = MuseBeacon()
    @State private var token = ""
    @State private var browsing = false
    @State private var note = ""
    private let store = MuseToken()

    private var paired: Bool {
        if case .paired = beacon.phase { true } else { false }
    }

    private func begin(_ found: String) {
        // Without a saved copy, this pairing still works.
        store.save(found)
        token = ""
        note = ""
        beacon.start(link, sdkToken: found)
    }

    /// The owner copied the token on Muse's page. iOS asks them before Inky can read it.
    private func collect() {
        guard UIPasteboard.general.hasStrings, let found = MuseToken.find(in: UIPasteboard.general.string ?? "") else {
            note = "No token was copied. Open the page again, create a token, tap Copy, then Done."
            return
        }
        UIPasteboard.general.items = []
        begin(found)
    }

    var body: some View {
        NavigationStack {
            Form {
                if !paired, beacon.phase != .approval {
                    Section {
                        Picker("Connect with", selection: $way) {
                            Text("With a computer").tag(Way.computer)
                            Text("With another phone").tag(Way.phone)
                        }
                        .pickerStyle(.segmented).accessibilityIdentifier("muse.pair.way")
                    } footer: {
                        Text("You do this once. The Muse app can’t find the iPhone it runs on, so the first connection needs a second device. After that, Inky works on its own.")
                    }
                }
                if case .paired(let account) = beacon.phase {
                    Section {
                        Label("Muse is connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } footer: {
                        Text(account.isEmpty ? "If you didn’t add this iPhone in the Muse app just now, forget Muse and pair again."
                             : "Account: \(account). If that isn’t yours, forget Muse and pair again.")
                    }
                } else if beacon.phase == .approval {
                    approval
                } else if way == .computer {
                    computerSteps
                } else if beacon.running {
                    steps
                } else {
                    tokenEntry
                }
                if case .failed(let reason) = beacon.phase {
                    Section { Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                }
            }
            .navigationTitle("Connect Muse").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(paired ? "Done" : "Cancel") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $browsing, onDismiss: collect) { MuseTokenPage().ignoresSafeArea() }
        .onChange(of: way) { _, way in
            beacon.stop()
            if way == .phone, let saved = store.load() { begin(saved) }
        }
        .interactiveDismissDisabled(beacon.running)
        // A locked iPhone can't be found by its name.
        .onChange(of: beacon.running) { _, running in UIApplication.shared.isIdleTimerDisabled = running }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            beacon.stop()
            token = ""
        }
    }

    @ViewBuilder private var computerSteps: some View {
        Section {
            Text("Muse Pair is a small app for your computer. It shows the QR code that connects Muse.")
            download("Mac", address: "museearth.ai/download/muse-pair",
                     install: "Open the downloaded file, drag Muse Pair to Applications, then open it.")
            download("Windows PC", address: "museearth.ai/download/muse-pair-windows",
                     install: "Unzip the downloaded file, then open Muse Pair.")
        } header: {
            Text("1. Get Muse Pair on your computer")
        } footer: {
            Text("Muse Pair is made by the developer of MuseDive, not by Meta or Inky. It handles your Muse token and connection.")
        }
        Section("2. Start pairing in Muse Pair") {
            Text("Muse Pair asks for a Muse SDK token. Open this page on the computer, sign in and create one.")
            ShareLink("Send the token page to the computer", item: MuseTokenPage.address)
        }
        Section("3. Add the device in the Muse app") {
            Text("On this iPhone, open the Muse app and go to Settings → Devices → Developer mode. Turn on Allow community devices.")
            Text("Go back to Devices, tap + and choose the device that Muse Pair names.")
        }
        Section {
            Button("Scan the QR code", systemImage: "qrcode.viewfinder", action: useCode)
                .accessibilityIdentifier("muse.pair.scan")
        } header: {
            Text("4. Scan the code on your computer")
        } footer: {
            Text("The code gives access to your Muse. Don’t photograph or share it.")
        }
    }

    private func download(_ computer: String, address: String, install: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(computer).font(.headline)
            Text("In the computer’s browser, open:").font(.footnote).foregroundStyle(.secondary)
            Text(address).font(.callout.monospaced()).textSelection(.enabled)
            Text(install).font(.footnote).foregroundStyle(.secondary)
            ShareLink("Send this link", item: URL(string: "https://" + address)!)
                .buttonStyle(.bordered).accessibilityLabel("Send the \(computer) link")
        }
        .padding(.vertical, 4)
    }

    private var approval: some View {
        Section {
            Text("A Muse app wants to connect to this iPhone. Approve only if you chose \(MuseBeacon.name) in your own Muse app just now.")
            Button("Approve", systemImage: "checkmark") { beacon.approve() }.accessibilityIdentifier("muse.pair.approve")
            Button("Don’t allow", systemImage: "xmark", role: .destructive) { beacon.stop() }
        } header: {
            Text("Is this you?")
        } footer: {
            Text("That Muse account will be able to see and control this iPhone during your sessions.")
        }
    }

    private var tokenEntry: some View {
        Section {
            Button("Get my token from Muse", systemImage: "key.fill") {
                note = ""
                browsing = true
            }
            .accessibilityIdentifier("muse.pair.getToken")
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.red) }
            if let saved = store.load() {
                Button("Pair with my saved token", systemImage: "link") { begin(saved) }
                Button("Remove saved token", systemImage: "trash", role: .destructive) {
                    store.delete()
                    note = "The saved token was removed from this iPhone."
                }
            }
            SecureField("Or paste it: mgst_…", text: $token)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityLabel("Muse SDK token").accessibilityIdentifier("muse.pair.token")
            Button("Start pairing") { if let found = MuseToken.find(in: token) { begin(found) } }
                .disabled(MuseToken.find(in: token) == nil).accessibilityIdentifier("muse.pair.start")
        } header: {
            Text("Muse SDK token")
        } footer: {
            Text("Sign in on Muse’s page, create a token, tap Copy, then Done. When iOS asks, allow pasting, and Inky does the rest. The token stays in this iPhone’s Keychain and is sent only to the Muse app you approve.")
        }
    }

    private var steps: some View {
        Section {
            HStack(spacing: 12) {
                ProgressView()
                Text(beacon.phase == .connected ? "The Muse app is connecting…" : "Waiting for the Muse app…")
            }
            Text("1. On the other phone or tablet, open the Muse app with your account. In Settings → Devices → Developer mode, turn on Allow community devices.")
            Text("2. Go back to Devices, tap + and choose \(MuseBeacon.name).")
            Text("3. On this iPhone, tap Approve within a minute.")
            Text("4. On the other device, for Wi-Fi, choose Use current connection. It needs no password.")
            Button("Stop pairing", role: .cancel) { beacon.stop() }
        } header: {
            Text("Add this iPhone on the other device")
        } footer: {
            if !beacon.wasReached { Text("Keep Inky open here until the other device finds it.") }
        }
    }
}

/// Muse's own page in Safari's protected view. Inky can't see what is typed or shown there.
private struct MuseTokenPage: UIViewControllerRepresentable {
    static let address = URL(string: "https://gadgets.muse.ai/settings/sdk-tokens")!

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: Self.address)
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
