<p align="center">
  <img src="Examples/CellUseDemo/App.xcassets/AppIcon.appiconset/Skydive.png" width="94" alt="Inky waveform">
</p>
<h1 align="center">Inky</h1>
<p align="center"><strong>Control your iPhone by voice, one verified step at a time.</strong></p>
<p align="center">iOS 27+ &nbsp; · &nbsp; Swift &amp; SwiftUI &nbsp; · &nbsp; <a href="https://github.com/oabdelmaksoud/Inky-Drive/releases/tag/v0.30.0">Developer preview 0.30.0 · Build 173</a></p>
<p align="center">
  <a href="https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/BUILD.md">Build for iPhone</a> &nbsp; · &nbsp;
  <a href="https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/INKY-TOOLS.md">Inky tools</a> &nbsp; · &nbsp;
  <a href="docs/screenshots/README.md">Screenshots</a> &nbsp; · &nbsp;
  <a href="https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/cloud-and-control.md">Assistants</a> &nbsp; · &nbsp;
  <a href="https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/SECURITY.md">Privacy &amp; safety</a>
</p>

<p align="center">
  <a href="docs/screenshots/chatgpt-home.png"><img src="docs/screenshots/chatgpt-home.png" width="32%" alt="ChatGPT home with Start sharing and voice controls"></a>
  &nbsp;
  <a href="docs/screenshots/muse-home.png"><img src="docs/screenshots/muse-home.png" width="32%" alt="Muse home with Call and Quiet modes"></a>
</p>
<p align="center"><sub>Captured on iPhone 15 Pro Max · Build 173 · <a href="docs/screenshots/README.md">See settings and listening timeout</a></sub></p>

> **Building Inky?** Start with the [build 173 source](https://github.com/oabdelmaksoud/Inky-Drive/tree/v0.30.0). The default branch still contains the earlier build 144 app.

Say **“Open Settings, scroll down twice, then scroll back up twice.”** Inky opens the app, checks what changed on screen and uses the new view for the next step. You can pause or stop sharing from Inky.

The app runs on the iPhone after setup. A local VPN connects it to the phone’s developer services for taps, typing and scrolling. No external touch hardware or always-on Mac is required. Online assistants still need an internet connection.

## Choose an assistant

| Mode | Good for | What the assistant receives |
| --- | --- | --- |
| **ChatGPT** | A live conversation while moving between apps | Microphone and screen stream through a signed-in ChatGPT session |
| **Muse** | Voice calls or Quiet mode with a paired Muse | Speech or messages and requested screen content |

Stop sharing before switching between ChatGPT and Muse. [Compare their controls and permissions](https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/cloud-and-control.md).

## Voice sessions in build 173

- **Parallel startup.** Inky prepares the selected assistant while it connects to the phone and requests screen sharing. Approve the iOS prompt, then wait for **Listening** before speaking.
- **Listening timeout.** Stop sharing, then open **Settings → Listening timeout** in either assistant. The setting applies to both. The default, **Never**, keeps sharing active through silence. Choose 1, 2, 5, 10, 15, 30 or 60 minutes to stop after inactivity.
- **Media playback.** When Inky detects other audio, it silences spoken replies and keeps listening for commands. Once playback stops, the next reply follows your usual voice setting.

## Try it on your phone

1. **Build and sign** with Xcode 27, a physical iPhone running iOS 27 or later and a team with Packet Tunnel access. Follow the [build guide](https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/BUILD.md) to prepare dependencies and generate the Xcode project.
2. **Pair the phone** in Developer Mode and approve the local VPN. Starting Inky’s VPN can disconnect another VPN.
3. **Choose an assistant.** Check its permissions before sharing. ChatGPT and Muse each have their own **Allow sending, buying and deleting** and **Extreme** switches. Extreme starts off and can permit actions with real consequences without another prompt.
4. **Start sharing** and approve the iOS prompt. Try “Open Calculator, clear it and enter 836.” Check the result, then tap **Stop**.

> [!IMPORTANT]
> The screen can include notifications and private messages. Close sensitive apps first. Button recognition can miss icons or unfamiliar labels. Leave automatic approval off for unfamiliar tasks and stay present during testing. [Read the safety guide](https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/SECURITY.md).

## How Inky handles interruptions

The capture pipeline keeps the newest waiting frame and rejects stale images. When the foreground app changes, Inky waits for fresh screen evidence and touch readiness. Recovery does not replay the previous gesture. Replies and session status can appear in the Dynamic Island.

[Architecture](https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/ARCHITECTURE.md) · [Device test results](https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/docs/VERIFICATION.md) · [Changelog](https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/CHANGELOG.md)

## Development

Run the Swift package tests from the repository root on macOS.

```sh
swift test --jobs 2 --no-parallel
```

See [Contributing](https://github.com/oabdelmaksoud/Inky-Drive/blob/v0.30.0/CONTRIBUTING.md) for focused checks and issue reporting. The generated Xcode project, local signing configuration and pairing data stay outside Git.

## Credits and license

Inky builds on [SkyPhone](https://github.com/anandx/skydive-ios) and [MuseDive for iPhone](https://github.com/notef-neighbor/musedive-iphone). This independent project is unaffiliated with Apple or the assistant providers.

[Apache 2.0](LICENSE) · [Source history](SOURCES.md) · [Notices](NOTICE) · [Third-party licenses and artwork](THIRD_PARTY_NOTICES.md)
