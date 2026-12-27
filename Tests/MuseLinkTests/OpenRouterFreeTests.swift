import Foundation
import Testing
@testable import MuseLink

struct OpenRouterFreeTests {
    @Test func exactFreeIDsOnly() {
        for id in ["openrouter/free", "vendor/model:free", "~vendor-name/chat-1.2:free"] {
            #expect(OpenRouterFree.isFree(id))
        }
        for id in ["free", "openrouter/auto", "x/y-free", "/y:free", "../a:free", "x/:free",
                   "x/y/z:free", "x/y:free:free", "x/y:free\n", "x/y?price=0:free", "x/y:paid"] {
            #expect(!OpenRouterFree.isFree(id))
        }
    }

    @Test func catalogFiltersAndSorts() throws {
        func row(_ id: String, _ name: String = "Other", pricing: [String: String] = ["prompt": "0", "completion": "0.0"],
                 input: [String] = ["text"], output: [String] = ["text"]) -> [String: Any] {
            ["id": id, "name": name, "pricing": pricing,
             "architecture": ["input_modalities": input, "output_modalities": output]]
        }
        let rows = [
            row("x/z:free", "Zed"), row("x/z:free", "Duplicate"), row("~x/a:free", "alpha", input: ["image", "text"]),
            row("openrouter/free"), row("x/paid"), row("x/notext:free", input: ["image"]),
            row("x/audio:free", output: ["audio"]), row("x/missing:free", pricing: ["prompt": "0"]),
            row("x/paid:free", pricing: ["prompt": "0.01", "completion": "0"]),
            row("x/fee:free", pricing: ["prompt": "0", "completion": "0", "request": "0.01"]),
            row("x/invalid:free", pricing: ["prompt": "0", "completion": "0USD"])
        ]
        let data = try JSONSerialization.data(withJSONObject: ["data": rows])
        let list = try OpenRouterFree.decode(data)
        #expect(list.map(\.id) == ["~x/a:free", "x/z:free"])
        #expect(list.map(\.name) == ["alpha", "Zed"])
    }

    @Test func malformedCatalog() {
        #expect(throws: CloudFailure.response) { try OpenRouterFree.decode(Data("{}".utf8)) }
    }
}
