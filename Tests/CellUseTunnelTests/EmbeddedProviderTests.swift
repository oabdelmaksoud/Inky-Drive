import Foundation
import Testing
@testable import CellUseTunnel

struct EmbeddedProviderTests {
    private func plugIns(_ items: [(name: String, identifier: String)]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for item in items {
            let bundle = root.appending(path: item.name)
            // macOS bundles keep Info.plist in Contents, iOS ones at the top level.
            let contents = bundle.appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": item.identifier, "CFBundlePackageType": "XPC!"],
                format: .xml, options: 0)
            try info.write(to: contents.appending(path: "Info.plist"))
        }
        return root
    }

    @Test func findsOnlyTheNamedExtension() throws {
        let root = try plugIns([("Tunnel.appex", "com.example.app.tunnel"), ("Other.bundle", "com.example.app.other")])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(EmbeddedProvider.isPresent(identifier: "com.example.app.tunnel", plugIns: root))
        #expect(!EmbeddedProvider.isPresent(identifier: "com.example.app.activity", plugIns: root))
        #expect(!EmbeddedProvider.isPresent(identifier: "com.example.app.other", plugIns: root))
    }

    @Test func anAppWithoutExtensionsHasNone() throws {
        #expect(!EmbeddedProvider.isPresent(identifier: "com.example.app.tunnel", plugIns: nil))
        #expect(!EmbeddedProvider.isPresent(identifier: "", plugIns: nil))
        let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(!EmbeddedProvider.isPresent(identifier: "com.example.app.tunnel", plugIns: missing))
    }
}
