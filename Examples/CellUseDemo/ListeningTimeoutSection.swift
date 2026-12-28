import MuseLink
import SwiftUI

struct ListeningTimeoutSection: View {
    @AppStorage(SharingTimeout.preferenceKey) private var period = SharingTimeout.defaultPeriod
    let active: Bool

    var body: some View {
        Section {
            Picker(selection: $period) {
                ForEach(SharingTimeout.Period.allCases, id: \.self) { option in
                    Text(label(for: option)).tag(option)
                }
            } label: {
                Label("Listening timeout", systemImage: "timer")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.listeningTimeout")
            .disabled(active)
        } footer: {
            if active {
                Text("Stop sharing to change the timeout for ChatGPT and Muse.")
            } else if period == .never {
                Text("ChatGPT and Muse keep sharing your screen and microphone during silence. Tap Stop when you’re done.")
            } else {
                Text("ChatGPT and Muse stop sharing after this much inactivity. Actions, replies and resuming restart the timer. Speaking adds up to 30 seconds.")
            }
        }
    }

    private func label(for option: SharingTimeout.Period) -> String {
        switch option {
        case .never: "Never"
        case .one: "1 minute"
        case .hour: "1 hour"
        default: "\(option.rawValue) minutes"
        }
    }
}
