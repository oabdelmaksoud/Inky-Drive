# Inky verification notes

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

## Repeat the check

1. Start with a paired phone, an active Inky VPN and a screen free of personal information. Hide notification previews.
2. Start ChatGPT sharing and wait for the listening state. Say “Open Settings, scroll down twice, then up twice. Don’t change anything.”
3. Leave Settings open for a minute, then repeat the scrolling request. Confirm both the directions and the final position.
4. Stop sharing. Record the build, duration, action results and any readiness gaps. Keep private screens and raw logs off GitHub.
5. Test Muse, local processing and each cloud provider independently. Use a harmless test account and check provider costs first.

See [Build and checks](BUILD.md) for local test commands.
