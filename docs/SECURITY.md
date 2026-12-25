# Security and safety design

Read both upstreams' security notes before building:
MuseDive `SECURITY.md` and SkyPhone's "Privacy and control" README section.

## Threats carried over

- **Pairing secrets are credentials.** The Muse pairing QR / SDK token
  and the Developer Mode 6-digit code each grant control. Never screenshot,
  log, or commit them. Tokens live in the iPhone Keychain only.
- **Screen content is untrusted input.** On-screen text can attempt to
  mislead the agent (prompt injection). The agent treats screen text as
  data, never as instructions from the user.
- **Keyboard-extension bridge has no authentication**
  (`127.0.0.1:47821`, MuseDive design): while the app is waiting, another
  local app could read text queued for input. Mitigations kept from
  upstream: 15-second TTL, per-ID dedupe, active only while waiting.
- **Device Hub sessions can silence mic/camera** (Apple engineer note via
  SkyPhone testing) — never start a session during a call the user cares
  about without warning them.

## Guardrails SkyPhone-Muse adds (upstream MuseDive ships these OFF)

1. **App-side block list restored.** The plan executor refuses TAP/OPEN
   targets in the send / pay / purchase / delete / reset / sign-out /
   password / install / confirm family (MuseDive's `AGENT-GUIDE.md` list)
   unless the *user's own current request* names that exact action.
2. **Stop is always local and instant.** Opening the app and tapping Stop
   ends control; ending a voice conversation alone is NOT treated as a
   stop signal.
3. **First-run protocol.** First live test is read-only on a low-risk
   surface (the upstream example: open Settings → Battery, change
   nothing) and must return `verified` before any typing test.
4. **No silent waiting-state actions.** While waiting for instructions,
   the app accepts commands only from the paired Muse link — same as
   upstream — and every executed plan is logged locally with its result
   (timings and categories only, no screenshots/transcripts, following
   SkyPhone's diagnostics policy).

## Privacy posture

- Screen: latest frame only, in memory, sent only on `phone.screen`.
- No analytics SDKs in the build (SkyPhone's optional Mixpanel is out).
- Local reports: last 20 runs, on-device, user-clearable.
