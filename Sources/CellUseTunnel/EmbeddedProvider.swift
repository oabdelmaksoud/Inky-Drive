import Foundation

/// Whether this app carries its own packet tunnel. A build signed without the
/// Network Extension capability has none and must never load VPN preferences.
enum EmbeddedProvider {
    static func isPresent(identifier: String, plugIns: URL?) -> Bool {
        guard !identifier.isEmpty, let plugIns,
              let entries = try? FileManager.default.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil)
        else { return false }
        return entries.contains {
            $0.pathExtension == "appex" && Bundle(url: $0)?.bundleIdentifier == identifier
        }
    }
}
