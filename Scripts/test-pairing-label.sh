#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import Foundation
import Network
let suite = "SkyPhone.LabelTest." + UUID().uuidString
let defaults = UserDefaults(suiteName:suite)!
defer { defaults.removePersistentDomain(forName:suite) }
let own = UUID().uuidString
let other = UUID().uuidString
let key = "skyphone.pairingLabel"
let endpoint = NWEndpoint.service(name: other, type: "_remotepairing-pairable-host._tcp",
                                  domain: "local.", interface: nil)
let txt = NWTXTRecord(["name": "Inky", "identifier": other])
let parsed = PairingHostLabel.host(endpoint: endpoint, metadata: .bonjour(NWTXTRecord(txt.data)))
precondition(parsed?.service == other && parsed?.name == "Inky")
precondition(PairingHostLabel.host(endpoint: endpoint, metadata: .none) == nil)
precondition(PairingHostLabel.host(endpoint: endpoint, metadata: .bonjour(NWTXTRecord(["model":"Mac"]))) == nil)
precondition(PairingHostLabel.hosts(in: nil).isEmpty)
@MainActor func label(_ hosts: [(String, String)]) -> String {
    PairingHostLabel.choose(ownService: own, hosts: hosts, defaults: defaults)
}
precondition(label([]) == "Inky" && defaults.string(forKey:key) == nil)
defaults.set("SQZ", forKey:key)
precondition(label([]) == "Inky")
precondition(label([(own.lowercased(), "Inky"), (other, "Inky SQZ"), (other, "Mac")]) == "Inky")
precondition(label([(own, "Inky"), (other, "inky")]) == "Inky SQZ")
let hosts = [(other, "Inky"), (UUID().uuidString, "Inky SQZ")]
let replacement = label(hosts)
precondition(replacement != "Inky SQZ" && replacement != "Inky")
precondition(label(hosts) == replacement)
precondition(label([]) == "Inky")
// The original SkyPhone app on the same iPhone is a different name.
precondition(label([(other, "SkyPhone"), (other, "SkyMuse")]) == "Inky")
for invalid in ["", "ABCDEF", "123", "a b", "aab", "A😀B", "I0O", "John’s iPhone"] {
    defaults.set(invalid,forKey:key)
    let resolved = label(hosts)
    precondition(resolved.wholeMatch(of:/Inky [A-HJ-NP-Z]{3}/) != nil)
    precondition(resolved == label(hosts))
}
print("Plain name, own rows, unrelated hosts, simultaneous collisions, suffix reuse and reset passed")
SWIFT
swiftc -swift-version 6 Examples/CellUseDemo/PairingHostLabel.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
