import Foundation

/// The public model catalog is independent of the user's API key and conversation.
public enum OpenRouterFree {
    public static let router = "openrouter/free"

    public struct Model: Identifiable, Sendable {
        public let id: String
        public let name: String
    }

    public static func isFree(_ id: String) -> Bool {
        id == router || (id.utf8.count <= 160 && id.wholeMatch(
            of: #/~?[A-Za-z0-9][A-Za-z0-9._-]*\/[A-Za-z0-9][A-Za-z0-9._-]*:free/#
        ) != nil)
    }

    public static func models() async throws -> [Model] {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let url = URL(string: "https://openrouter.ai/api/v1/models")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CloudFailure.unavailable
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> [Model] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["data"] as? [[String: Any]] else { throw CloudFailure.response }
        var seen = Set<String>()
        var models: [Model] = []
        for row in rows {
            guard let id = row["id"] as? String, id != router, isFree(id),
                  let pricing = row["pricing"] as? [String: String],
                  pricing["prompt"] != nil, pricing["completion"] != nil,
                  pricing.values.allSatisfy({ $0.wholeMatch(of: #/0(\.0+)?/#) != nil }),
                  let architecture = row["architecture"] as? [String: Any],
                  (architecture["input_modalities"] as? [String])?.contains("text") == true,
                  architecture["output_modalities"] as? [String] == ["text"],
                  seen.insert(id).inserted else { continue }
            let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            models.append(Model(id: id, name: name.isEmpty ? id : name))
        }
        return models.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }
}
