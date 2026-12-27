import Foundation
import Testing
@testable import MuseLink

@MainActor struct MuseAvatarPackTests {
    private let prefix = "/api/gadget/identity/avatar?"
    private let mp4 = Data([0, 0, 0, 20]) + Data("ftypisom".utf8)

    private func identity(image: [String: String], videos: [String: Any] = [:]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["avatar": [
            "image": image, "video_variants": videos,
            "still_renditions": ["sizes": [768, 128, 512], "formats": ["webp"]]
        ]]])
    }

    @Test func selectsPairedVariantsAndBoundedRendition() async throws {
        let json = try identity(image: ["light": prefix + "i=light", "dark": prefix + "i=dark"],
                                videos: ["idle": ["light": prefix + "v=idle"],
                                         "working": ["dark": prefix + "v=work"]])
        var paths = [String]()
        let pack = try await MuseAvatarPack.fetch(dark: true) { path, limit in
            paths.append(path)
            if paths.count == 1 { #expect(limit == 8192); return json }
            if paths.count == 2 { #expect(limit == 2 * 1024 * 1024); return Data([1]) }
            #expect(limit == 8 * 1024 * 1024)
            return mp4
        }
        #expect(paths == ["/api/gadget/identity", prefix + "i=dark&size=512&format=webp",
                          prefix + "v=idle", prefix + "v=work"])
        #expect(pack.image == Data([1]))
        #expect(pack.idle == mp4)
        #expect(pack.working == mp4)
        #expect(!pack.incomplete)
    }

    @Test func rejectsUntrustedAssets() async throws {
        for path in ["https://example.org/avatar", "/api/gadget/control", prefix, prefix + "a\r\nb",
                     prefix + "a#fragment", prefix + String(repeating: "a", count: 512)] {
            let json = try identity(image: ["light": path])
            do {
                _ = try await MuseAvatarPack.fetch(dark: false) { url, _ in
                    #expect(url == "/api/gadget/identity")
                    return json
                }
                Issue.record("Invalid image was accepted")
            } catch let error as URLError { #expect(error.code == .resourceUnavailable) }
        }
    }

    @Test func optionalFailuresPreserveStill() async throws {
        let json = try identity(image: ["light": prefix + "i=a"], videos: [
            "idle": ["light": prefix + "v=idle"], "working": ["light": "https://example.org/video"],
            "making_something": ["light": prefix + "v=make"]
        ])
        let pack = try await MuseAvatarPack.fetch(dark: false) { url, _ in
            if url == "/api/gadget/identity" { return json }
            #expect(url.hasPrefix(prefix))
            if url.hasSuffix("idle") { throw URLError(.resourceUnavailable) }
            return Data([2])
        }
        #expect(pack.image == Data([2]))
        #expect(pack.idle == nil)
        #expect(pack.working == nil)
        #expect(pack.incomplete)
    }

    @Test(arguments: ["missing", "invalidPath", "failed", "malformed"])
    func distinguishesUnavailableFromFailedClips(_ scenario: String) async throws {
        let path = scenario == "invalidPath" ? "/unrelated" : prefix + "v=idle"
        let json = try identity(image: ["light": prefix + "i=a"],
                                videos: scenario == "missing" ? [:] : ["idle": ["light": path]])
        let pack = try await MuseAvatarPack.fetch(dark: false) { url, _ in
            if url == "/api/gadget/identity" { return json }
            if url == path {
                if scenario == "failed" { throw URLError(.timedOut) }
                return Data("invalid".utf8)
            }
            return Data([1])
        }
        #expect(pack.idle == nil)
        #expect(pack.incomplete == (scenario == "failed" || scenario == "malformed"))
    }

    @Test func cancellationIsNotAnOptionalFailure() async throws {
        let json = try identity(image: ["light": prefix + "i=a"], videos: ["idle": ["light": prefix + "v=idle"]])
        do {
            _ = try await MuseAvatarPack.fetch(dark: false) { url, _ in
                if url == "/api/gadget/identity" { return json }
                if url.hasSuffix("idle") { throw CancellationError() }
                return Data([3])
            }
            Issue.record("Cancellation was ignored")
        } catch is CancellationError {}
    }
}
