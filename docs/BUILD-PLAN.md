# Build plan

> Historical planning notes. See the [current architecture](ARCHITECTURE.md) and [build instructions](BUILD.md).

Effort is engineering-days, not hours. The Mac is the build machine;
nothing in Phases 1–4 can be validated from a cloud VM alone — every
phase ends with a physical-iPhone check.

## Phase 0 — Architecture (this repo, done)
- [x] Architecture, security design, source attribution
- [ ] Code-level port map: read SkyPhone's touch-delivery and session
      code against MuseDive's `MuseBridge` / `PhoneController` and list,
      per file, keep / replace / rewrite (read-only analysis; produces
      `docs/PORT-MAP.md`)

## Phase 1 — SkyPhone baseline, unmodified
- [ ] Clone skydive-ios on the Mac; Xcode 27; unique bundle ID + team ID
      in `Config/Local.xcconfig`
- [ ] Build, sign, install on the iPhone (iOS 27, Developer Mode on)
- [ ] Complete Developer Mode pairing (6-digit code) + developer image
- [ ] Verify the stock app passes its own screen + touch checks
- Gate: stock SkyPhone session works end-to-end with its own backend.
  If the baseline doesn't run, stop — do not start the port on a broken
  base.

## Phase 2 — Session swap
- [ ] Remove OpenAI sign-in / WebRTC session start from the session path
- [ ] Port MuseDive's `MuseNoise` + `MusePairing` + `MuseBridge` into the
      app target; register the gadget; confirm "connected to Muse,
      waiting for instructions" on device (MuseDive's `testCheckMuse`
      equivalent)
- Gate: Muse (from a normal Muse client) can invoke `device.health`
  and `device.guide` on the phone.

## Phase 3 — Touch re-pointing
- [ ] Introduce a single output protocol at `PhoneController`'s boundary
      (tap / swipe / key / type / home / back)
- [ ] Implement it over SkyPhone's Device Hub touch delivery; delete the
      AdvLink/BLE implementation behind the same boundary (keep in git
      history, not in the build)
- [ ] Wire `phone.run` plan execution to the new output; SEE verification
      unchanged (OCR on latest frame)
- Gate: the read-only first test passes — "Show me the Battery screen.
  Leave all settings unchanged." → `verified`.

## Phase 4 — Typing
- [ ] ASCII via Device Hub key events; verify in Notes
- [ ] Port the keyboard extension + localhost bridge for non-ASCII/emoji;
      clipboard-hop fallback; verify insertion (`committed: true`) on
      device for a mixed ASCII + emoji string
- Gate: MuseDive's reference test string types and verifies on screen.

## Phase 5 — Guardrails and hardening
- [ ] Restore the app-side block list (see `SECURITY.md`)
- [ ] Stop-control check: Stop ends control mid-plan; voice-end alone
      does not leave a live plan running
- [ ] VPN-conflict behaviour documented in-app (Tailscale disconnects
      during a session; tunnel teardown restores it)
- [ ] Mic-during-control test (Device Hub mic-silence caveat)

## Standing blockers / owner decisions
- Mac must be online and used interactively for Phases 1–4 (Xcode,
  signing, pairing codes are entered on the phone by the owner).
- Apple dev team must support Network Extensions; a free personal team
  may not — verify in Phase 1 before porting anything.
- iOS version on the target iPhone must be 27+ (both upstreams require
  it); confirm in Settings → General → About before Phase 1.
