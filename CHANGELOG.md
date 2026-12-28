# Changelog

## [Inky 0.30.0 · Build 181](https://github.com/oabdelmaksoud/Inky-Drive/releases/tag/v0.30.0-build-181) · Developer preview

- Added optional [AssistiveTouch Long Press setup](README.md#start-chatgpt-with-assistivetouch) to the ChatGPT home screen and Settings.
- The guide opens Inky’s actions in Shortcuts and links to AssistiveTouch settings. You choose the gesture on your iPhone and approve each screen share in iOS.

## [Inky 0.30.0 · Build 173](https://github.com/oabdelmaksoud/Inky-Drive/releases/tag/v0.30.0) · Developer preview

- ChatGPT and Muse now prepare their connections in parallel with phone setup and the iOS screen sharing prompt. Phone control waits for approval and a fresh connection.
- Both assistants share a **Listening timeout** setting. It defaults to **Never**. Timed options range from one minute to one hour.
- Voice sessions keep listening while Inky detects other media. Spoken replies stay quiet during playback and follow the saved preference on the next reply.
- The assistant picker now offers ChatGPT and Muse. Each has separate **Allow sending, buying and deleting** and **Extreme** switches. Extreme defaults to off.

On an iPhone 15 Pro Max over Wi-Fi, both assistants answered the same spoken question twice, including once after relaunch. The sharing prompt appeared in about 1.5 seconds. Time to **Listening** varied from about 10 to 12 seconds, including iOS confirmation and test automation.

## Inky 0.30.0 · Build 144 · Earlier preview

- Added the selected provider’s transaction permission to the main screen. Settings and the home screen use the same preference.
- Improved screen recovery with bounded frame encoding, separate motion checks for taps and scrolling, and counters for touch readiness gaps.
- Added provider-specific Dynamic Island indicators, voice feedback and local pairing through the embedded tunnel.
- Added Muse, on-device processing and configurable Claude, Gemini, OpenAI API and OpenRouter routes alongside ChatGPT.

See [verification notes](docs/VERIFICATION.md) for what was tested on a phone and what was checked in the archive.

## Earlier CellUse history

### 0.1.0-alpha.2

- Optional `CellUseTunnel` SwiftPM product with an embedded packet-tunnel provider
  and host connection controller.
- App-extension template, signing entitlements and standalone iOS host example
  for developers bundling the connection inside their own apps.
- IPv4 route validation, packet checksum/payload tests and unsigned iOS
  app/extension build checks.

### 0.1.0-alpha.1

Initial developer preview, derived from Phone Probe build 20.

- Root `CellUse` Swift package: observation/action protocol, ordered runner,
  bounded input delivery, replay/freshness checks and redacted diagnostics.
- Separate `CellUseRuntime` Apple adapter with native session ownership checks,
  cancellation, screenshots and tap/swipe/US-ASCII input.
- Reference iOS app branded cell-use (build 21), including local VPN routing,
  pairing, ordinary/continued background work and scripted experiments.
- Pinned, checksum-verified DeviceHub/idevice transport patches and build scripts.
- Apache-2.0 original source, retained upstream notices, setup and integration docs.
