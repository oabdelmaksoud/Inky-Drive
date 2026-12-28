# Build Inky for iPhone

Use the **CellUseDemo** scheme in **SkyMuseVPN.xcodeproj**. The installed app is called **Inky**. The project and target names reflect the underlying phone-control components.

## Before you start

- Use a Mac with Xcode 27 selected as the active developer toolchain. Install the iOS 27 SDK and connect a physical iPhone running iOS 27 or later with Developer Mode enabled.
- Install Git, Python 3, XcodeGen, ripgrep and Rust via rustup. The native build also uses the macOS tools `rsync`, `patch` and `security`.
- Sign in to Xcode with an Apple Developer Program team that can provision **Network Extensions → Packet Tunnel** for the app and tunnel extension. A free Personal Team cannot provision this configuration.
- Allow network access for the first dependency download. Keep the phone unlocked during setup.

## 1. Prepare the native dependency

Run the following from the repository root. The bootstrap script checks the Device Hub revision and patch hashes against [dependencies.json](../dependencies.json). It stops if the existing checkout has unexpected edits.

```sh
python3 Scripts/test-bootstrap.py
python3 Scripts/bootstrap.py
export RUSTUP_TOOLCHAIN=1.95.0
rustup toolchain install "$RUSTUP_TOOLCHAIN" --profile minimal
rustup target add --toolchain "$RUSTUP_TOOLCHAIN" aarch64-apple-ios aarch64-apple-ios-sim
bash Scripts/build-glide-pairing.sh
```

The pairing script patches a working copy in `.build/glide-pairing` and installs the resulting framework at `.build/devicehub/Rust/Artifacts/DeviceHubFFI.xcframework`. Xcode needs this framework and the local Device Hub packages. Repeat this step when the pinned revision or native patches change.

## 2. Configure signing

Copy [Config/Local.xcconfig.example](../Config/Local.xcconfig.example) to `Config/Local.xcconfig` if you do not already have one. Replace the example values with your own unique bundle ID and Apple team ID.

```xcconfig
PROBE_BUNDLE_ID = com.example.inky
PROBE_TEAM = YOUR_TEAM_ID
```

The project derives two more identifiers from the base ID. Keep all three targets on the same team with automatic signing.

| Target | Bundle ID | Purpose |
| --- | --- | --- |
| CellUseDemo | Base ID | Inky app and tunnel configuration |
| SkyMuseTunnel | Base ID + `.tunnel` | Local packet tunnel |
| SkydiveActivity | Base ID + `.activity` | Live Activity and Dynamic Island |

Keep the local configuration, signing material, pairing records and provider keys out of Git. Changing the base ID creates a separate installation that can require fresh pairing and sign-in.

## 3. Generate and run

The current project creates the empty `.build/cellular` folder during generation. If you downloaded the original [build 173 source archive](https://github.com/oabdelmaksoud/Inky-Drive/releases/tag/v0.30.0), run `mkdir -p .build/cellular` first. Xcode expects the folder even when you skip the optional shortcut.

```sh
xcodegen generate --spec project-skymuse-vpn.yml
open SkyMuseVPN.xcodeproj
```

Wait for package resolution, select **CellUseDemo** and your iPhone, then choose **Product → Run**. Regenerate the project after adding sources or changing a project spec. The generated Xcode project is ignored by Git.

In Inky, complete **Phone setup**. Allow Local Network access and approve Inky’s local VPN when prompted. Follow the pairing instructions under **Settings → Privacy & Security → Developer Mode** on the phone. Keep the pairing code private.

For a first check, close sensitive apps, select a configured provider, review its action permissions and tap **Start sharing**. Approve the entire screen and ask the assistant to open Calculator. Verify the result on the phone, then tap **Stop**. A simulator or successful build alone cannot verify pairing, touch delivery or recovery.

### Optional cellular shortcut

Wi-Fi testing does not require the shortcut. For cellular startup, follow **Start without Wi-Fi** in the app. The shortcut name is still **SkyMuse Cellular VPN**. It temporarily switches cellular data off and back on. If it stops midway, turn cellular data back on in Settings.

To bundle an importable shortcut, first build a signed device app. Set the paths below to match your signing configuration and signed app. Create the destination directory before running the [shortcut generator](../Scripts/make-cellular-shortcut.py).

```sh
bundle_id=com.example.inky
app_path=/path/to/CellUseDemo.app
mkdir -p ".build/cellular/$bundle_id"
python3 Scripts/make-cellular-shortcut.py ".build/cellular/$bundle_id" --app "$app_path"
xcodegen generate --spec project-skymuse-vpn.yml
```

Rebuild the app in Xcode. The shortcut is specific to the signing team and bundle ID, and installation still needs approval on the phone.

## Unsigned developer archive

For a generic debug build, run `bash Scripts/build-macos.sh` on a Mac with the prerequisites above. It writes `.build/Inky-unsigned.ipa` using the example bundle ID `com.example.inky`. It omits the top-level cellular shortcut folder from the IPA and leaves your local shortcuts in place. The archive still needs signing before installation.

To check that archive, run the following from the repository root. Use a separate output directory to keep the local report apart from published checksums.

```sh
python3 Scripts/verify-release.py --artifact .build/Inky-unsigned.ipa --output .build/archive-check
```

The verifier checks bundle IDs, versions, required extensions, architecture, licenses and common signing files. Review any archive separately for private build paths and configuration before sharing it.

## Checks

Run the package tests and focused macOS checks from the repository root.

```sh
swift test --jobs 2 --no-parallel
python3 Scripts/test-package-unsigned.py
bash Scripts/test-live.sh
bash Scripts/test-live-png.sh
bash Scripts/test-renderer.sh
bash Scripts/test-sharing-attempt.sh
bash Scripts/test-parallel-startup.sh
bash Scripts/test-diagnostics.sh
```

For an additional packaging check, pass `--skymuse --app` and the path to the signed `CellUseDemo.app` to [verify-embedded-tunnel.py](../Scripts/verify-embedded-tunnel.py). This checks the embedded tunnel, bundle identifiers and device architecture. Confirm VPN startup and screen control separately on the phone.
