# Sources and attribution

Inky (originally SkyPhone-Muse) is a derivative combination of two Apache 2.0 projects.

## Imported code

The skydive-ios source was imported on 2026-12-25 from https://github.com/anandx/skydive-ios,
commit `42217f2` (version 0.30.0, build 116), and then modified here. Its `Docs/` folder is
`docs/skydive/` and its README is `docs/skydive/UPSTREAM-README.md`. `.git` and `.github` were
left out. `LICENSE`, `NOTICE`, `Licenses/` and `THIRD_PARTY_NOTICES.md` came with it.

Inky build 132 selectively adapts work from three SkyPhone pull requests
that were still open when reviewed. The base remains `42217f2`.

- [#112](https://github.com/anandx/skydive-ios/pull/112) at `aed9d6e6` supplied
  saved VPN profile recovery, frame handling and ordered action acknowledgments.
- [Draft #115](https://github.com/anandx/skydive-ios/pull/115) at `4f607583`
  informed scroll targeting and safeguards after rejected keyboard input.
- [Draft #118](https://github.com/anandx/skydive-ios/pull/118) at `94816716`
  informed Wi-Fi readiness checks and pairing retries.

These are partial ports. Inky retains its own VPN requirement, Muse capture
integration and provider configuration.

From MuseDive for iPhone, commit `9f3711b` (Copyright 2026 notef, Apache 2.0), now also its Bluetooth pairing
(`MuseSetup.swift`, `MuseBeacon.swift`) and the format of its voice notes (`MuseMessages.swift`, `MuseSpeech.swift`):

| Here | From | Change |
|---|---|---|
| `Sources/MuseLink/MuseNoise.swift`, `MusePairing.swift` | `Sources/Core/` (same names) | Only the header line |
| `Sources/MuseLink/MusePlan.swift` | `Sources/Core/PilotPlan.swift` | Renamed; its empty safety policy removed |
| `Sources/MuseLink/MuseLink.swift`, `MuseSession.swift` | `Sources/Device/MuseBridge.swift` | Rewritten around the same protocol |
| `Sources/MuseLink/MuseCatalog.swift`, `MuseSafety.swift` | command list and `docs/AGENT-GUIDE.md` | New text; its list of protected words, extended |
| `Examples/CellUseDemo/MuseScanner.swift` | `Sources/Device/QRCodeScannerView.swift` | Adapted |
| `Tests/MuseLinkTests/MuseProtocolTests.swift` | `Tests/MuseProtocolTests.swift` | Same test vectors, run by Swift Testing |

The Noise, pairing, link and test-vector files are translated from the Muse Gadget SDK, commit
`6a1630e`, Copyright (c) Meta Platforms, Inc. and affiliates, Apache 2.0. The voice call
(`Sources/MuseLink/MuseVoiceWire.swift` and `MuseVoiceCall.swift`) follows `voice_call.py` at commit `1c26f96`. Talking in messages
(`Sources/MuseLink/MuseMessages.swift`) follows `link_client.py` and `muse_turn.py` at the same commit. Nothing based on
ESP32 iPhone Agent was imported. The app's icon, firmware and avatar were not imported.

| Project | Repo | License | Used for |
|---|---|---|---|
| MuseDive for iPhone | https://github.com/notef-neighbor/musedive-iphone | Apache 2.0 | Muse gadget link (Noise pairing, SDK token), `phone.*` command surface, plan executor (`ADVPILOT 1` format, verified / not_verified / blocked), OCR screen reading, keyboard-extension typing bridge |
| SkyPhone (skydive-ios) | https://github.com/JuanQuenga/skydive-ios (also fork: https://github.com/anandx/skydive-ios) | Apache 2.0 | iOS 27 Device Hub pairing + developer-image personalization, embedded tunnel (Network Extension), screenshot capture pipeline, touch delivery |
| cell-use / DeviceHub / idevice / WebRTC | credited in skydive-ios README | per upstream | Underlying device-channel libraries SkyPhone builds on |

Both upstreams are independent community projects with no affiliation
with or endorsement by Meta, OpenAI, or Apple.
