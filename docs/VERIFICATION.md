# Inky verification notes

## Build 181 · AssistiveTouch setup

The unsigned Release IPA passed the arm64, bundle ID, extension, version, license and checksum checks. The archive contains one discoverable **Start Inky** action and both AssistiveTouch setup entry points. All 385 Swift package tests passed, along with the packaging, setup, sharing, startup, diagnostics and rendering checks.

On an iPhone running build 180, a long press on the floating button launched Inky with ChatGPT selected and displayed the first-use confirmation. The shortcut had been saved and assigned in iOS. The new build 181 setup screens have not been tested on a fresh iPhone installation.

## Build 173 · ChatGPT and Muse

On an iPhone 15 Pro Max over Wi-Fi, both assistants answered the same spoken question twice, including one run after relaunching Inky. The tests stopped each session and checked that Inky returned to idle. All four runs started assistant preparation before phone setup and screen sharing finished.

| Time from tapping Start sharing | ChatGPT | Muse |
| --- | --- | --- |
| Sharing prompt visible | 1.51–1.52 s | 1.51–1.55 s |
| Listening visible to the test runner | 9.88–10.88 s | 10.06–12.13 s |

The runner waited for the iOS sharing panel to close before checking **Listening**. The times include approval and automation delays. These four samples do not establish an overall startup speedup. They did not cover cellular startup or commands during playback.

The signed development build was tested on the phone. The separate [unsigned release archive](https://github.com/oabdelmaksoud/Inky-Drive/releases/tag/v0.30.0) passed package, extension and checksum checks. See the [screenshots](screenshots/README.md) and [benchmark guide](BENCHMARK.md).

## Build 144 · Release archive

The iOS Release archive passed local signing checks for the host, packet tunnel and Live Activity. All three reported version 0.30.0 and build 144. The archive contains the provider-specific home switch. This check does not establish TestFlight availability or verify the new layout on hardware.

All 291 Swift package tests passed with `swift test --jobs 2 --no-parallel`. A parallel run during compilation failed the timing-sensitive `aLateConfirmationStillBringsTheAnswer` test. Its serial rerun passed.

## Build 143 · Physical iPhone

With ChatGPT selected and entire-screen sharing active, the tester asked Inky to open Settings, scroll down twice and up twice. After an idle period, the tester repeated the four scrolls without reopening Settings.

| Session observation | Result |
| --- | --- |
| Session duration | 202 seconds |
| Accepted actions | 1 app launch and 8 scrolls |
| Scroll confirmation time | 515–618 ms |
| Rejected actions, navigation timeouts and interruptions | 0 each |
| Temporary touch unavailability | 1 gap of 613 ms, recovered automatically |
| Shared images consumed by the native layer | 220 |

This was a single supervised session. Device load, other apps, network conditions and provider behavior can change the outcome. The measurements cover action confirmation rather than total time from speech to completion.

## Repeat the scrolling check

1. Start with a paired phone, an active Inky VPN and a screen free of personal information. Hide notification previews.
2. Start ChatGPT sharing and wait for the listening state. Say “Open Settings, scroll down twice, then up twice. Don’t change anything.”
3. Leave Settings open for a minute, then repeat the scrolling request. Confirm both the directions and the final position.
4. Stop sharing. Record the build, duration, action results and any readiness gaps. Keep private screens and raw logs off GitHub.
5. Select Muse and repeat the same instructions in Call mode. Verify the final screen and Stop behavior separately for each assistant.

See [Build and checks](BUILD.md) for local test commands.
