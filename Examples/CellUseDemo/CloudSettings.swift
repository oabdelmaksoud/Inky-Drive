import SwiftUI
import Security
import MuseLink

private enum CloudKeys {
    static func query(_ provider: CloudProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "skymuse.cloud.api",
         kSecAttrAccount as String: provider.rawValue]
    }

    static func read(_ provider: CloudProvider) -> String? {
        var q = query(provider)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let bytes = result as? Data else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    static func write(_ value: String?, for provider: CloudProvider) throws {
        let q = query(provider)
        guard let value else {
            let status = SecItemDelete(q as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudFailure.configuration }
            return
        }
        let data = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(q as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            var item = q
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = Data(value.utf8)
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CloudFailure.configuration }
    }
}

struct CloudSettings: View {
    let useProvider: () -> Void
    let removedProvider: () -> Void
    private nonisolated static let choice = "skymuse.cloud.provider"
    nonisolated static var selected: CloudProvider? {
        UserDefaults.standard.string(forKey: choice).flatMap(CloudProvider.init(rawValue:))
    }
    nonisolated static var providerName: String { selected?.rawValue ?? "Choose a provider" }

    /// A removed provider must never silently switch to a different saved account.
    static func restoreAvailableProvider() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: choice) != nil, selected == nil else { return }
        defaults.removeObject(forKey: choice)
        defaults.removeObject(forKey: "skymuse.cloud.sawGuide")
        for key in [Assistant.key, Assistant.wandKey] where defaults.string(forKey: key) == Assistant.cloud.rawValue {
            defaults.set(Assistant.apple.rawValue, forKey: key)
            defaults.set(false, forKey: Assistant.automaticSharingKey)
        }
    }

    static var activeModelLabel: String {
        guard let provider = selected else { return providerName }
        let id = savedModel(provider)
        guard !id.isEmpty else { return provider.rawValue }
        if provider == .openRouter {
            if id == OpenRouterFree.router { return "Auto · Free" }
            if OpenRouterFree.isFree(id), let name = id.split(separator: "/").last {
                return String(name.dropLast(":free".count)) + " · Free"
            }
        }
        return provider.modelLabel(for: id)
    }

    static var homeSummary: String {
        guard let selected else { return "Choose a model." }
        let summary = "\(selected.rawValue) may receive requests and screen text."
        if selected == .openRouter, OpenRouterFree.isFree(savedModel(selected)) { return summary }
        return summary + " Charges may apply."
    }

    static var disclosure: String {
        guard let selected else { return "Choose a provider and model to use cloud assistance." }
        if selected == .openRouter, OpenRouterFree.isFree(savedModel(selected)) {
            return "Simple commands run on this iPhone. OpenRouter and its free model hosts may receive requests and visible text, including notifications, and suggest phone actions. Free usage limits apply."
        }
        return "Simple commands run on this iPhone. Requests and visible screen text, including notifications, may be sent to \(selected.rawValue) and its model hosts. They can suggest phone actions. API charges may apply."
    }
    static func client() throws -> CloudMind {
        guard let provider = selected,
              let key = CloudKeys.read(provider) else { throw CloudFailure.configuration }
        return try CloudMind(provider: provider, model: savedModel(provider), key: key)
    }
    #if DEBUG && SKYMUSE_WG_CHECK
    static func freeCheckClient() throws -> CloudMind? {
        let model = savedModel(.openRouter)
        guard selected == .openRouter, OpenRouterFree.isFree(model),
              CloudPermission(provider: .openRouter).allows(model: model, hasKey: CloudKeys.read(.openRouter)?.isEmpty == false)
        else { return nil }
        return try client()
    }
    #endif
    static var ready: Bool { (try? client()) != nil }
    private static func savedModel(_ provider: CloudProvider) -> String {
        UserDefaults.standard.string(forKey: "skymuse.cloud.model." + provider.rawValue) ?? ""
    }

    var body: some View {
        Section {
            ForEach(CloudProvider.allCases, id: \.self) { provider in
                NavigationLink {
                    ProviderModels(provider: provider, useProvider: useProvider, removedProvider: removedProvider)
                        .id(provider)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(provider.rawValue)
                        let saved = Self.savedModel(provider)
                        if !saved.isEmpty {
                            Text(verbatim: provider.modelLabel(for: saved))
                                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .accessibilityIdentifier("cloud.provider." + provider.rawValue)
            }
        } header: {
            Text("Automatic Mode · API providers")
        } footer: {
            Text("Choose a provider to see its models. Simple commands stay on this iPhone. Complex requests can use your API key and incur charges.")
        }
    }

    private struct ProviderModels: View {
        let provider: CloudProvider
        let useProvider: () -> Void
        let removedProvider: () -> Void
        @State private var preset: String?
        @State private var customID: String
        @State private var key = ""
        @AppStorage private var autoApproveAll: Bool
        @AppStorage private var allowTransactions: Bool
        @AppStorage(MuseLive.autonomyKey(.cloud)) private var autonomy = ActionAutonomy.balanced
        @State private var stored = false
        @State private var consent = false
        @State private var status = ""
        @State private var checkID: UUID?
        @State private var accessStatus = ""
        @State private var showingFreeModels = false
        @State private var freeModels: [OpenRouterFree.Model] = []
        @State private var catalogFailed = false

        init(provider: CloudProvider, useProvider: @escaping () -> Void, removedProvider: @escaping () -> Void) {
            self.provider = provider
            let approvalKey = ActionApprovalRoute.cloud(provider).key
            _autoApproveAll = AppStorage(wrappedValue: false, approvalKey)
            _allowTransactions = AppStorage(wrappedValue: false, TransactionPermission.key(for: approvalKey))
            self.useProvider = useProvider
            self.removedProvider = removedProvider
            let saved = CloudSettings.savedModel(provider)
            let custom = !saved.isEmpty && !provider.suggestedModels.contains(saved)
                && !(provider == .openRouter && OpenRouterFree.isFree(saved))
            _preset = State(initialValue: custom ? nil : (saved.isEmpty ? provider.suggestedModels.first : saved))
            _customID = State(initialValue: custom ? saved : "")
        }

        private var model: String {
            (preset ?? customID).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        private var permission: CloudPermission {
            CloudPermission(provider: provider, defaults: .standard)
        }

        private var allowRequests: Binding<Bool> {
            Binding(get: { consent }, set: { allowed in
                consent = allowed
                status = ""
                if !allowed, permission.allows(model: model, hasKey: stored), permission.revoke() {
                    status = "Sharing off. Your key is still saved."
                    removedProvider()
                }
            })
        }

        private var isFree: Bool {
            provider == .openRouter && OpenRouterFree.isFree(model)
        }

        private var freeSection: some View {
            Section {
                option(OpenRouterFree.router, label: "Auto · Free models only")
                if let preset, preset != OpenRouterFree.router, OpenRouterFree.isFree(preset), !showingFreeModels {
                    option(preset, label: provider.modelLabel(for: preset))
                }
                DisclosureGroup("Choose a specific free model", isExpanded: $showingFreeModels) {
                    if showingFreeModels {
                        if catalogFailed {
                            Text("Free model list unavailable. Reopen this list to retry or choose Auto.")
                                .font(.footnote)
                        } else if freeModels.isEmpty {
                            ProgressView("Loading free models…")
                        }
                        if let preset, preset != OpenRouterFree.router, OpenRouterFree.isFree(preset),
                           !freeModels.contains(where: { $0.id == preset }) {
                            option(preset, label: "Selected · " + provider.modelLabel(for: preset))
                        }
                        ForEach(freeModels) { item in
                            option(item.id, label: item.name)
                        }
                    }
                }
                .task(id: showingFreeModels) {
                    guard showingFreeModels else { return }
                    catalogFailed = false
                    do {
                        let models = try await OpenRouterFree.models()
                        guard !Task.isCancelled else { return }
                        freeModels = models
                        catalogFailed = models.isEmpty
                    } catch {
                        guard !Task.isCancelled else { return }
                        freeModels = []
                        catalogFailed = true
                    }
                }
            } header: {
                Text("Free models")
            } footer: {
                Text("Auto lets OpenRouter choose a free model for each request. Availability and rate limits vary. Inky won’t switch to a paid model.")
            }
        }

        private var missingInput: Bool {
            model.isEmpty || (!stored && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        var body: some View {
            Form {
                if provider == .openRouter { freeSection }
                Section {
                    ForEach(provider.suggestedModels.filter { $0 != OpenRouterFree.router }, id: \.self) { id in
                        option(id, label: provider.modelLabel(for: id))
                    }
                    option(nil, label: "Custom model ID")
                    if preset == nil {
                        TextField(provider == .openRouter ? "author/model" : "Model ID from " + provider.rawValue,
                                  text: $customID)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                            .accessibilityIdentifier("cloud.customModel")
                    }
                } header: {
                    Text(provider == .openRouter ? "Paid and custom models" : provider.rawValue + " models")
                } footer: {
                    Text("Choose a chat model that follows JSON instructions. Model access depends on your account.")
                }
                Section {
                    if provider == .claude {
                        Link("Get an API key in Claude Console", destination: URL(string: "https://platform.claude.com/settings/keys")!)
                        Text("Claude API billing is separate from your Claude subscription. Sign in to Console and paste your API key here.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if provider == .openRouter {
                        Link("Get an OpenRouter API key", destination: URL(string: "https://openrouter.ai/settings/keys")!)
                        Text(isFree ? "Free models require an OpenRouter key. Usage limits apply." : "This selection may use paid credits.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if provider == .gemini {
                        Link("Get an API key in Google AI Studio", destination: URL(string: "https://aistudio.google.com/apikey")!)
                        Text("Sign in to Google AI Studio and paste your Gemini API key here.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    SecureField(stored ? "Key saved · enter to replace" : provider.rawValue + " API key", text: $key)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("cloud.key")
                    if provider == .claude || provider == .gemini {
                        Button(checkID == nil ? "Check API access" : "Checking API access…") {
                            status = ""
                            accessStatus = ""
                            checkID = UUID()
                        }
                        .disabled(missingInput || checkID != nil)
                        .accessibilityIdentifier("cloud.checkAccess")
                        Text(accessStatus.isEmpty ? "Checks the model list with your key. No prompt or screen text is sent." : accessStatus)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Toggle("Allow requests and visible screen text to go to " + provider.rawValue + " and its model hosts", isOn: allowRequests)
                        .accessibilityIdentifier("cloud.allowRequests")
                        #if DEBUG
                        .id("cloud.allowRequests")
                        #endif
                    TransactionToggle(allowAll: autoApproveAll, guided: autonomy == .guided, allowed: $allowTransactions)
                        .disabled(!stored || !key.isEmpty)
                        .accessibilityIdentifier("cloud.allowTransactions")
                    Toggle(isOn: $autoApproveAll) {
                        Text("Auto-approve all " + provider.rawValue + " actions")
                        Text("Includes sending, buying and deleting without asking while sharing.")
                        if !stored || !key.isEmpty {
                            Text("Save your key first. Changing keys turns this off.")
                        }
                    }
                    .disabled(!stored || !key.isEmpty)
                    .accessibilityIdentifier("cloud.autoApproveAll")
                    #if DEBUG
                    .id("cloud.autoApproveAll")
                    #endif
                    Button("Save and use " + provider.rawValue) { save() }
                        .disabled(!consent || missingInput)
                    if stored {
                        Button("Remove " + provider.rawValue + " key", role: .destructive) { removeKey() }
                    }
                    if !status.isEmpty { Text(status).font(.footnote) }
                } header: {
                    Text(provider.rawValue + " API access")
                } footer: {
                    Text(isFree
                         ? "Your key stays in this iPhone’s Keychain. Visible text can include private notifications. Each question can use several free requests."
                         : "Your key stays in this iPhone’s Keychain. Visible text can include private notifications. Each request may use multiple billable calls. Saving makes no API call.")
                }
            }
            .navigationTitle(provider.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                stored = CloudKeys.read(provider) != nil
                consent = permission.allows(model: model, hasKey: stored)
            }
            .onChange(of: model) { _, newModel in
                consent = permission.allows(model: newModel, hasKey: stored)
                status = ""
                resetCheck()
            }
            .onChange(of: key) { _, _ in resetCheck() }
            .onDisappear { resetCheck() }
            .task(id: checkID) { [checkID] in
                guard let checkID, checkID == self.checkID else { return }
                let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let result: String
                do {
                    let client = try CloudMind(provider: provider, model: model,
                                               key: secret.isEmpty ? CloudKeys.read(provider) ?? "" : secret)
                    try await client.checkAccess()
                    result = "Model list accessible. The selected model hasn’t been tested."
                } catch {
                    result = (error as? CloudFailure)?.localizedDescription ?? "Couldn’t check API access."
                }
                guard !Task.isCancelled, checkID == self.checkID else { return }
                accessStatus = result
                self.checkID = nil
            }
        }

        private func resetCheck() {
            checkID = nil
            accessStatus = ""
        }

        private func option(_ id: String?, label: String) -> some View {
            Button { preset = id } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: label).foregroundStyle(.primary)
                        if let id {
                            Text(verbatim: id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer()
                    if preset == id { Image(systemName: "checkmark").fontWeight(.semibold) }
                }.contentShape(Rectangle())
            }
            .accessibilityAddTraits(preset == id ? .isSelected : [])
            .accessibilityIdentifier("cloud.model." + (id ?? "custom"))
        }

        private func removeKey() {
            resetCheck()
            do {
                try CloudKeys.write(nil, for: provider)
                autoApproveAll = false
                allowTransactions = false
                stored = false
                key = ""
                consent = false
                if permission.revoke() { removedProvider() }
                status = "Key removed."
            } catch { status = "Couldn’t remove the key. Unlock your iPhone and try again." }
        }

        private func save() {
            let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard consent else { return }
            resetCheck()
            do {
                _ = try CloudMind(provider: provider, model: model, key: secret.isEmpty ? CloudKeys.read(provider) ?? "" : secret)
                if !secret.isEmpty, secret != CloudKeys.read(provider) {
                    autoApproveAll = false
                    allowTransactions = false
                    try CloudKeys.write(secret, for: provider)
                }
                permission.save(model: model)
                key = ""
                stored = true
                useProvider()
                status = "Saved. The selected model hasn’t been tested."
            } catch { status = "Couldn’t save. Check the model ID and API key, then try again." }
        }
    }
}

#if DEBUG
extension CloudSettings {
    @ViewBuilder static func checkPermissionView() -> some View {
        let preview = ProcessInfo.processInfo.arguments.drop(while: { $0 != "--preview-provider" }).dropFirst().first
        if preview == "ChatGPT" {
            NavigationStack {
                Form { ChatGPTProtection(active: false) }
                    .navigationTitle("ChatGPT")
                    .settingsBackground()
            }
            .allowsHitTesting(false)
        } else if let selected = preview.flatMap(CloudProvider.init(rawValue:)) ?? selected {
            NavigationStack {
                ScrollViewReader { proxy in
                    ProviderModels(provider: selected, useProvider: {}, removedProvider: {})
                        .task {
                            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                            proxy.scrollTo("cloud.autoApproveAll", anchor: .center)
                        }
                }
            }
            .allowsHitTesting(false)
        } else {
            Text("No saved provider")
        }
    }

    /// Only fixed public questions reach the models. Discard any frames locally.
    static func checkFreeModels(sharing: Bool) async {
        StartTrace.note("free check started")
        defer { StartTrace.note("free check ended") }
        guard let key = CloudKeys.read(.openRouter), !key.isEmpty else {
            StartTrace.note("free check key unavailable")
            return
        }
        let permission = CloudPermission(provider: .openRouter)
        guard permission.allows(model: savedModel(.openRouter), hasKey: true) else {
            StartTrace.note("free check permission unavailable")
            return
        }
        let capture = sharing ? LiveDisplayCapture() : nil
        defer { capture?.close() }
        do {
            try await Task.sleep(for: .seconds(1))
            if let capture {
                try await capture.open(deliver: { _, _ in }, onGap: {}, fail: {})
                guard capture.running else { return }
                StartTrace.note("free check sharing active")
            }
        } catch {
            StartTrace.note("free check sharing stopped")
            return
        }
        let activity = SessionActivity()
        activity.start(provider: .openRouter)
        if sharing { activity.update(.sharing) }
        defer { activity.end() }
        let catalog: [String]
        do { catalog = try await OpenRouterFree.models().map(\.id) }
        catch {
            StartTrace.note("free check catalog unavailable")
            catalog = []
        }
        let preferred = ["liquid/lfm-3-1.7b:free", "recursive/flint-v1.1:free"]
        var models = [OpenRouterFree.router]
        for id in preferred + catalog where catalog.contains(id) && !models.contains(id) {
            models.append(id)
            if models.count == 3 { break }
        }
        let questions = [("France", "Paris"), ("Italy", "Rome"), ("Japan", "Tokyo")]
        var checks = zip(models, questions).map { ($0.0, $0.1.0, $0.1.1, false) }
        if sharing { checks.append((OpenRouterFree.router, "France", "Paris", true)) }
        for (id, country, city, long) in checks {
            guard !Task.isCancelled, OpenRouterFree.isFree(id), capture?.running != false,
                  permission.allows(model: savedModel(.openRouter), hasKey: true) else { return }
            let label = "free check " + id + (long ? " long" : "")
            StartTrace.note(label + " asking")
            do {
                let client = try CloudMind(provider: .openRouter, model: id, key: key)
                let work = AppleWork(screen: { throw CloudFailure.response },
                                     act: { _ in throw CloudFailure.response },
                                     mind: client.mind, pause: { _ in throw CloudFailure.limit })
                let format = long ? "Answer in one full sentence of 10 to 14 words." : "Answer only with the city name."
                let result = try await work.run("What is the capital of \(country)? \(format)")
                guard capture?.running != false else { return }
                guard case .said(let answer) = result,
                      !long || answer.split(whereSeparator: { $0.isWhitespace }).count >= 5,
                      answer.split(whereSeparator: { !$0.isLetter }).contains(where: { $0.lowercased() == city.lowercased() }) else {
                    StartTrace.note(label + " unexpected answer")
                    continue
                }
                StartTrace.note(label + " verified")
                let shown = await activity.checkFreeReply(answer)
                guard capture?.running != false else { return }
                if sharing { StartTrace.note(label + " sharing active") }
                StartTrace.note(label + (shown ? " island confirmed" : " island unavailable"))
            } catch let failure as CloudFailure {
                StartTrace.note(label + " " + String(describing: failure))
            } catch {
                StartTrace.note(label + " stopped")
                return
            }
        }
    }
}
#endif
