#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation

func token(_ text: String) -> [String: Any] {
    ["type":"computer.ink", "tool":"text1", "text":text]
}
func native(_ tool: String, _ fields: [String: Any]) -> [String: Any] {
    ["type":"computer.ink", "ink":fields.merging(["tool":tool]) { _, new in new }]
}

let a = CGPoint(x: 100, y: 200), b = CGPoint(x: 300, y: 400)
for shape in [ScreenInk.Shape.circle, .box, .line, .arrow, .pen] {
    let expected = ScreenInk(shape: shape, points: [a,b])
    let marker = token("[[draw:\(shape.rawValue):100,200;300,400]]")
    precondition(ScreenInk.isDrawing(marker) && ScreenInk.parse(marker) == expected)
    precondition(ScreenInk.parse(native(shape.rawValue, ["points":[[100,200],[300,400]]])) == expected)
    precondition(ScreenInk.parse(native("text", ["text":marker["text"]!])) == expected)
}
let rect = native("rectangle", ["x":100,"y":200,"width":200,"height":200])
precondition(ScreenInk.parse(rect) == ScreenInk(shape:.box, points:[a,b]))
let arrow = native("arrow", ["start":["x":100,"y":200],"end":["x":300,"y":400]])
precondition(ScreenInk.parse(arrow) == ScreenInk(shape:.arrow, points:[a,b]))
let path = (0..<128).map { [$0,5] }
precondition(ScreenInk.parse(native("pen", ["points":path]))?.points.count == 128)
precondition(ScreenInk.parse(native("pen", ["points":path + [[129,6]]])) == nil)
precondition(ScreenInk.parse(native("line", ["points":path])) == nil)
precondition(ScreenInk.parse(native("box", ["x":4090,"y":10,"width":7,"height":1])) == nil)
let json = Data(#"{"type":"computer.ink","tool":"line","points":[[true,1],[3,5]]}"#.utf8)
let boolean = try JSONSerialization.jsonObject(with:json) as! [String:Any]
precondition(ScreenInk.parse(boolean) == nil)
for bad in ["circle:1,2;1,3","box:1,2;3,2","pen:1,2","line:1,2;1,2","line:0,0;1,1;",
            "line:0,0;4097,1","arrow:1,-1;1,1","line:nan,0;1,2","box:inf,0;1,1","tap:1,2;3,4"] {
    let cmd = token("[[draw:\(bad)]]")
    precondition(ScreenInk.isDrawing(cmd) && ScreenInk.parse(cmd) == nil)
}
precondition(!ScreenInk.isDrawing(token("Regular reply")))
precondition(ScreenInk.parse(["type":"computer.text", "text":"[[draw:pen:1,2;3,4]]"]) == nil)
print("Screen drawings, malformed input, message isolation and bounds passed")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/ScreenInk.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
