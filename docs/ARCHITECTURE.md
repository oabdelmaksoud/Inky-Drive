# Architecture

## Data flow

```
User (voice in Muse app, or a Muse client)
        │
        ▼
Muse (VM)  ── gadget link (Noise_XX, Protobuf ServiceFrame) ──►  iPhone app
        ▲                                                          │
        │   phone.screen → one JPEG frame + Vision OCR texts       │ phone.tap / type /
        └──────────────────────────────────────────────────────────┘ swipe / open / key
                                                                           │
                                                                           ▼
                                                        Device Hub session (developer
                                                        channel, tunnelled back to the
                                                        phone via embedded Network
                                                        Extension) → touch injection
```

## Layers

1. **Session layer (from MuseDive)** — `MuseNoise` / `MusePairing` /
   `MuseBridge`: establishes the encrypted Muse gadget connection using
   the SDK token / pairing QR, registers the device, and dispatches
   `link.invoke` calls to the command surface. Replaces SkyPhone's OpenAI
   sign-in + WebRTC session entirely. No audio or screen data leaves the
   phone except (a) the single latest screenshot + OCR text when Muse
   calls `phone.screen`, and (b) the user's voice when they talk to Muse
   through the normal Muse app.

2. **Command surface (from MuseDive)** — `phone.screen`,
   `camera.capture`, `phone.tap`, `phone.type`, `phone.swipe`,
   `phone.open`, `phone.key`, `phone.home`, `phone.back`, `phone.run`
   (plan executor), `device.health`, `device.guide`. Plans use the
   `ADVPILOT 1` text format (OPEN / TAP / SEE / BACK / SCROLL / WAIT /
   TYPE / ENTER, max 16 steps) and return
   `verified | not_verified | blocked`.

3. **Screen layer (merged)** — SkyPhone's frame pipeline (resize off the
   main thread, skip duplicate frames, wait for a fresh frame after a tap)
   feeding MuseDive's "latest frame only, send on request" policy and its
   Vision OCR text extraction.

4. **Touch layer (from SkyPhone)** — Device Hub interactive session over
   the embedded tunnel. Maintains contact through a drag; rejects queued
   input from an earlier screen after navigation. This replaces MuseDive's
   AdvLink BLE commands (`move / flick / click / key / type` to an ESP32
   HID board) one-for-one at the `PhoneController` boundary.

5. **Typing (merged, hardest part)** — ASCII can go through Device Hub
   key events. Non-ASCII / emoji uses MuseDive's custom keyboard
   extension (localhost bridge `127.0.0.1:47821`, `/next` + `/ack` with
   insertion verification), with the clipboard-hop paste as fallback —
   the same fallback chain MuseDive already verifies on device.

## Pairing (one time)

1. Build & install from Xcode (unique bundle ID, Network Extensions team).
2. In-app: allow Local Network + the local VPN; enable Developer Mode.
3. Start pairing → 6-digit code → Settings → Privacy & Security →
   Developer Mode → select the app → enter code (keep it private).
4. "Prepare iPhone" downloads/personalizes the developer image; touch and
   screen checks must pass.
5. Add the device in the Muse app (Settings → Devices) via Muse Pair /
   SDK token, as in MuseDive.
6. Future sessions reuse both saved pairings; the Mac is not needed.

## Deliberate differences from the upstreams

- **No OpenAI anywhere.** No ChatGPT sign-in, no WebRTC media stream.
- **No continuous streaming.** Screen data is one frame per `phone.screen`
  call (MuseDive policy), not SkyPhone's continuous WebRTC feed.
- **Safety blocks restored.** See `SECURITY.md`.
