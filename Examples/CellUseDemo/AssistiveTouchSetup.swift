import Accessibility
import AppIntents
import SwiftUI

struct AssistiveTouchSetup: View {
    let finish: () -> Void
    @State private var showSettingsPath = false

    var body: some View {
        Form {
            Section("1. Save Start Inky") {
                Text("Already saved Start Inky in All Shortcuts? Skip to step 2.")
                Text("Open the menu on **Start Inky** and choose **Use in New Shortcut**. Save it as **Start Inky**, then return here.")
                ShortcutsLink()
                    .accessibilityIdentifier("assistiveTouch.shortcuts")
                DisclosureGroup("Can’t find the action?") {
                    Text("In All Shortcuts, tap **+**, then **Edit** if needed. Search for **Start Inky**, add that action and save the shortcut as **Start Inky**.")
                }
            }

            Section {
                Text("Turn on AssistiveTouch. Choose **Long Press → Shortcuts → Start Inky**, then tap **Done**.")
                Button("Open AssistiveTouch settings", systemImage: "gearshape") {
                    Task { await openAssistiveTouch() }
                }
                .accessibilityIdentifier("assistiveTouch.settings")
                if showSettingsPath {
                    Text("Open Settings → Accessibility → Touch → AssistiveTouch.")
                        .accessibilityIdentifier("assistiveTouch.manualPath")
                }
            } header: {
                Text("2. Assign Long Press")
            } footer: {
                Text("If you already use Long Press, choose an unused gesture instead. You can keep Single-Tap and your menu as they are.")
            }

            Section("3. Try it with ChatGPT") {
                Text("Return to Inky, tap **Finish setup** and make sure ChatGPT is selected. Hold the floating AssistiveTouch button to start Inky.")
                Text("Inky asks for confirmation on first use. Each session requires iOS approval to share your entire screen and microphone with OpenAI.")
                Button("Finish setup", action: finish)
                    .accessibilityIdentifier("assistiveTouch.finish")
            }
        }
        .navigationTitle("AssistiveTouch")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func openAssistiveTouch() async {
        guard AccessibilitySettings.canOpenSettings(for: .assistiveTouch) else {
            showSettingsPath = true
            return
        }
        do {
            try await AccessibilitySettings.openSettings(for: .assistiveTouch)
        } catch {
            showSettingsPath = true
        }
    }
}
