import Foundation

/// Media only. The Gadget API's identity and private asset URLs never enter the cache.
public struct MuseAvatarPack: Codable, Sendable {
    public let image: Data
    public let idle: Data?
    public let working: Data?
    /// A clip was advertised at a valid path, but could not be loaded.
    public let incomplete: Bool

    private static let prefix = "/api/gadget/identity/avatar?"

    private static func validPath(_ path: String) -> Bool {
        path.hasPrefix(prefix) && path.utf8.count > prefix.utf8.count && path.utf8.count < 512 &&
        path.utf8.allSatisfy { (33...126).contains($0) && $0 != 34 && $0 != 35 && $0 != 92 }
    }

    /// Read the paired Gadget identity, then fetch only same-service avatar paths.
    /// A still is required, while video variants vary by Muse and deployment.
    @MainActor
    static func fetch(dark: Bool, get: (String, Int) async throws -> Data) async throws -> MuseAvatarPack {
        typealias Object = [String: Any]
        let metadata = try await get("/api/gadget/identity", 8192)
        try Task.checkCancellation()
        guard metadata.count <= 8192,
              let root = try JSONSerialization.jsonObject(with: metadata) as? Object,
              let ok = root["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
              let result = root["result"] as? Object,
              let avatar = result["avatar"] as? Object else { throw URLError(.cannotParseResponse) }

        func path(_ variants: Any?) -> String? {
            guard let urls = variants as? Object else { return nil }
            return (dark ? ["dark", "light"] : ["light", "dark"])
                .compactMap { urls[$0] as? String }.first(where: validPath)
        }

        guard var still = path(avatar["image"]) else { throw URLError(.resourceUnavailable) }
        if let renditions = avatar["still_renditions"] as? Object,
           let formats = renditions["formats"] as? [String], formats.contains("webp"),
           let sizes = renditions["sizes"] as? [Int] {
            let available = sizes.filter { (1...2048).contains($0) }.sorted()
            if let edge = available.first(where: { $0 >= 512 }) ?? available.last {
                let rendition = still + "&size=\(edge)&format=webp"
                if validPath(rendition) { still = rendition }
            }
        }

        let imageLimit = 2 * 1024 * 1024
        let image = try await get(still, imageLimit)
        guard !image.isEmpty, image.count <= imageLimit else { throw URLError(.cannotDecodeContentData) }
        let videos = avatar["video_variants"] as? Object

        var incomplete = false
        func clip(_ roles: [String]) async throws -> Data? {
            try Task.checkCancellation()
            guard let url = roles.compactMap({ path(videos?[$0]) }).first else { return nil }
            let limit = 8 * 1024 * 1024
            do {
                let data = try await get(url, limit)
                guard data.count <= limit, data.dropFirst(4).starts(with: "ftyp".utf8) else {
                    incomplete = true
                    return nil
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                incomplete = true
                return nil
            }
        }
        let idle = try await clip(["idle"])
        let working = try await clip(["working", "making_something", "waiting_for_subagents"])
        try Task.checkCancellation()
        return MuseAvatarPack(image: image, idle: idle, working: working, incomplete: incomplete)
    }
}
