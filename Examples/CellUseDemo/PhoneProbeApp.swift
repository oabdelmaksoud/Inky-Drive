import MuseLink
import PhoneProbeCore
import SwiftUI
import UIKit

@main
struct PhoneProbeApp: App {
    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--enable-skymuse-cellular"),
           UserDefaults.standard.object(forKey: OfflineLaunch.automaticKey) == nil {
            UserDefaults.standard.set(true, forKey: OfflineLaunch.automaticKey)
            StartTrace.note("automatic cellular enabled")
        }
        #endif
        CloudSettings.restoreAvailableProvider()
        SessionActivity.clearPreviousSessions()
        ContinuedWork.shared.prepareConfiguration()
    }
    var body: some Scene {
        WindowGroup { AssistantHome() }
    }
}
