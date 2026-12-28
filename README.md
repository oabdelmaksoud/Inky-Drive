<p align="center">
  <img src="Examples/CellUseDemo/App.xcassets/AppIcon.appiconset/Skydive.png" width="94" alt="Inky waveform">
</p>
<h1 align="center">Inky</h1>
<p align="center"><strong>Control your iPhone by voice, one verified step at a time.</strong></p>
<p align="center">iOS 27+ &nbsp; · &nbsp; Swift &amp; SwiftUI &nbsp; · &nbsp; <a href="https://github.com/oabdelmaksoud/Inky-Drive/releases/tag/v0.30.0-build-181">Developer preview 0.30.0 · Build 181</a></p>
<p align="center">
  <a href="docs/BUILD.md">Build for iPhone</a> &nbsp; · &nbsp;
  <a href="docs/INKY-TOOLS.md">Inky tools</a> &nbsp; · &nbsp;
  <a href="docs/screenshots/README.md">Screenshots</a> &nbsp; · &nbsp;
  <a href="docs/cloud-and-control.md">Assistants</a> &nbsp; · &nbsp;
  <a href="docs/SECURITY.md">Privacy &amp; safety</a>
</p>

<p align="center">
  <a href="https://github.com/oabdelmaksoud/Inky-Drive/releases/download/v0.30.0-build-181/Inky-0.30.0-181-unsigned.ipa"><strong>Download unsigned IPA · Build 181</strong></a> &nbsp; · &nbsp;
  <a href="https://github.com/oabdelmaksoud/Inky-Drive/releases/download/v0.30.0-build-181/SHA256SUMS">SHA-256 checksum</a> &nbsp; · &nbsp;
  <a href="CHANGELOG.md">Changelog</a>
  <br><sub>Installation requires signing with an Apple Developer team that has Packet Tunnel access.</sub>
</p>

**New in build 181** — [Start ChatGPT with AssistiveTouch](#start-chatgpt-with-assistivetouch). Inky guides you through assigning **Start Inky** to a long press on the floating button. You can keep your existing single-tap menu.

<p align="center">
  <a href="docs/screenshots/chatgpt-home.png"><img src="docs/screenshots/chatgpt-home.png" width="32%" alt="ChatGPT home with Start sharing and voice controls"></a>
  &nbsp;
  <a href="docs/screenshots/muse-home.png"><img src="docs/screenshots/muse-home.png" width="32%" alt="Muse home with Call and Quiet modes"></a>
</p>
<p align="center"><sub>Captured on iPhone 15 Pro Max · Build 173 · <a href="docs/screenshots/README.md">See settings and listening timeout</a></sub></p>

Say **“Open Settings, scroll down twice, then scroll back up twice.”** Inky opens the app, checks what changed on screen and uses the new view for the next step. You can pause or stop sharing from Inky.

The app runs on the iPhone after setup. A local VPN connects it to the phone’s developer services for taps, typing and scrolling. No external touch hardware or always-on Mac is required. Online assistants still need an internet connection.

## Choose an assistant

| Mode | Good for | What the assistant receives |
| --- | --- | --- |
| **ChatGPT** | A live conversation while moving between apps | Microphone and screen stream through a signed-in ChatGPT session |
| **Muse** | Voice calls or Quiet mode with a paired Muse | Speech or messages and requested screen content |

Stop sharing before switching between ChatGPT and Muse. [Compare their controls and permissions](docs/cloud-and-control.md).

## Voice sessions

- **Parallel startup.** Inky prepares the selected assistant while it connects to the phone and requests screen sharing. Approve the iOS prompt, then wait for **Listening** before speaking.
- **Listening timeout.** Stop sharing, then open **Settings → Listening timeout** in either assistant. The setting applies to both. The default, **Never**, keeps sharing active through silence. Choose 1, 2, 5, 10, 15, 30 or 60 minutes to stop after inactivity.
- **Media playback.** When Inky detects other audio, it silences spoken replies and keeps listening for commands. Once playback stops, the next reply follows your usual voice setting.

## Try it on your phone

1. **Build and sign** with Xcode 27, a physical iPhone running iOS 27 or later and a team with Packet Tunnel access. Follow the [build guide](docs/BUILD.md) to prepare dependencies and generate the Xcode project.
2. **Pair the phone** in Developer Mode and approve the local VPN. Starting Inky’s VPN can disconnect another VPN.
3. **Choose an assistant.** Check its permissions before sharing. ChatGPT and Muse each have their own **Allow sending, buying and deleting** and **Extreme** switches. Extreme starts off and can permit actions with real consequences without another prompt.
4. **Start sharing** and approve the iOS prompt. Try “Open Calculator, clear it and enter 836.” Check the result, then tap **Stop**.

> [!IMPORTANT]
> The screen can include notifications and private messages. Close sensitive apps first. Button recognition can miss icons or unfamiliar labels. Leave automatic approval off for unfamiliar tasks and stay present during testing. [Read the safety guide](docs/SECURITY.md).

### Start ChatGPT with AssistiveTouch

After phone setup, select ChatGPT and tap **Set up AssistiveTouch Long Press**. If you dismiss the tip, you can reopen it from **Settings → AssistiveTouch Long Press**.

1. In Shortcuts, open the menu on **Start Inky**, choose **Use in New Shortcut** and save it as **Start Inky**. Skip this step if it’s already in All Shortcuts.
2. Return to Inky and tap **Open AssistiveTouch settings**. Turn on AssistiveTouch, then choose **Long Press → Shortcuts → Start Inky → Done**. If Long Press already has a job, pick an unused gesture. You can keep the existing menu and single-tap action.
3. Return to Inky, tap **Finish setup** and leave ChatGPT selected. Hold the floating button to start. Inky asks for permission on first use, and iOS asks you to approve each screen share.

## How Inky handles interruptions

The capture pipeline keeps the newest waiting frame and rejects stale images. When the foreground app changes, Inky waits for fresh screen evidence and touch readiness. Recovery does not replay the previous gesture. Replies and session status can appear in the Dynamic Island.

[Architecture](docs/ARCHITECTURE.md) · [Device test results](docs/VERIFICATION.md) · [Changelog](CHANGELOG.md)

## Development

Run the Swift package tests from the repository root on macOS.

```sh
swift test --jobs 2 --no-parallel
```

See [Contributing](CONTRIBUTING.md) for focused checks and issue reporting. The generated Xcode project, local signing configuration and pairing data stay outside Git.

## Credits and license

Inky builds on [SkyPhone](https://github.com/anandx/skydive-ios) and [MuseDive for iPhone](https://github.com/notef-neighbor/musedive-iphone). This independent project is unaffiliated with Apple or the assistant providers.

[Apache 2.0](LICENSE) · [Source history](SOURCES.md) · [Notices](NOTICE) · [Third-party licenses and artwork](THIRD_PARTY_NOTICES.md)
