# SkyPhone-Muse

Voice/task control of an iPhone by **Muse** — with **no external hardware**
and **no ChatGPT**.

SkyPhone-Muse combines the two open-source approaches that each solve half
the problem:

| Half | Source project | What it provides |
|---|---|---|
| Virtual finger | [skydive-ios](https://github.com/JuanQuenga/skydive-ios) ("SkyPhone") | iOS 27 Developer Mode / Device Hub channel, looped back to the phone through an embedded local VPN tunnel, injects taps/swipes/typing with **no ESP32 board** |
| Muse brain | [musedive-iphone](https://github.com/notef-neighbor/musedive-iphone) ("MuseDive") | A working, device-verified Swift implementation of the Muse gadget link (Noise pairing, SDK token) exposing `phone.screen / tap / type / swipe / open / key / home / back / run` |

SkyPhone-Muse replaces SkyPhone's OpenAI session layer (ChatGPT sign-in,
WebRTC screen+mic streaming to OpenAI) with MuseDive's Muse gadget link,
and re-points MuseDive's `PhoneController` output from its Bluetooth HID
board to SkyPhone's Device Hub touch delivery.

**Result:** Muse sees the screen (single frame + OCR text, on request —
not a continuous stream), decides, and the phone taps itself. No board to
buy, carry, or charge. Nothing goes to OpenAI.

## Status

Phase 0 — architecture and build plan (see `docs/`). No upstream code has
been ported yet; the port is Phase 1+ in `docs/BUILD-PLAN.md`.

## Requirements (inherited from both upstreams)

- iPhone on **iOS 27 or later**, Developer Mode enabled
- Mac with **Xcode 27** for building/signing (no App Store release exists
  for the Device Hub approach — it is a developer-channel feature)
- Apple development team that supports the **Network Extensions**
  capability (for the embedded tunnel)
- A Muse account + Muse gadget SDK token (gadgets.muse.ai)
- First pairing is done once on the phone (6-digit Developer Mode code +
  developer image personalization); after that the Mac is not needed

## Known constraints

- Activating the embedded tunnel disconnects other VPNs (incl. Tailscale)
  for the session.
- Apple Device Hub interactive sessions may disable microphone/camera
  input (noted by an Apple engineer and in SkyPhone's testing) — voice
  input *while* Muse is driving must be tested, not assumed.
- The app layer must carry its own safety discipline: upstream MuseDive
  ships with its hard block list empty. SkyPhone-Muse's guardrails are
  specified in `docs/SECURITY.md` and are part of the build, not an
  afterthought.

## License

Apache License 2.0 (both upstream projects are Apache 2.0).
See `SOURCES.md` for full attribution.
