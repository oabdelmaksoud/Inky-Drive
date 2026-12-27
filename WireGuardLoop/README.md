# SkyMuse built-in WireGuard

From a prepared SkyMuse checkout with the native dependencies, XcodeGen and Rust installed, run these commands at the repository root.

```sh
rustup target add aarch64-apple-ios
cargo build --manifest-path WireGuardLoop/Cargo.toml --release --locked --target aarch64-apple-ios
xcodegen generate --spec project-skymuse-wireguard.yml
xcodegen generate --spec project-skymuse-wireguard-check.yml
```

Open the desired project in Xcode, select the **CellUseDemo** scheme and run on a physical iPhone. Both projects inherit the same app identifier. Installing either can replace the other.

## Phone control

**SkyMuseWireGuard.xcodeproj** embeds the packet tunnel in SkyMuse. No separate WireGuard app or SkyPhone VPN is needed. Configure `PROBE_TEAM` and `PROBE_BUNDLE_ID` in `Config/Local.xcconfig`. Both the app and its `.tunnel` extension need [Network Extensions signing](https://developer.apple.com/documentation/xcode/configuring-network-extensions/) with Packet Tunnel enabled. A Personal Team cannot sign this capability. Approve the VPN configuration on the iPhone before testing live phone control.

## Component check

**SkyMuseWireGuardCheck.xcodeproj** supports Personal Team signing. Use **Debug** and add `--check-skymuse-wireguard` under **Edit Scheme → Run → Arguments Passed On Launch**. Keep the app open for 90 seconds. The check sends 360 synthetic packets through the embedded WireGuard engine and counts distinct valid replies. It never activates a VPN or borrows another app’s tunnel.

For real provider decisions, first select OpenRouter Free in the wand, save a valid key and enable **Allow Requests**. The check sends a fixed arithmetic task and simulated keypad labels to the selected free model. Requests consume free quota, with zero price limits and no paid fallback. Success requires three cloud decisions choosing 2, 4 and 5 in order without local digit planning. Look for `wgcheck` entries in `Library/Application Support/Muse/start-trace.json`.

The check performs no real taps or screen capture. Live disconnections, background operation and screen sharing require a separate test with the signed tunnel.
