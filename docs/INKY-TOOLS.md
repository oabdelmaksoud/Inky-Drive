# Inky tools

While Inky is idle, tap the stack beside Settings or use **Open Inky tools** in Shortcuts. This shortcut requires device authentication and opens the tools without starting a session. The main assistant selection stays unchanged.

## Before sharing

**Practice and draw** offers a simulated Settings task without pairing. You can also pick a screenshot, search recognized text, tap a label and mark up the image. Work stays in the guide and is discarded when closed. It cannot draw over unrelated apps.

**Before sharing** checks saved setup, permissions, the network path, VPN status and device conditions. Refresh after changing Settings. A saved account or pairing still needs a live check at startup.

If Inky’s VPN drops during startup, Inky can retry the existing enabled profile once. When no other tunnel interfaces are active, the usual single-profile recovery applies. If other tunnel interfaces are active, Inky requires the same set it saw alongside its working VPN, checks again after a short wait and verifies that the peer still routes over Wi-Fi or cellular. If these checks fail, use **Reconnect** after checking your network.

## Run a routine

Choose **New routine** and give it a short spoken name such as *General settings*. Review the steps and save.

```text
Open Settings
Tap General
See About
```

Select the wand, start sharing, wait for Listening and say “Run routine General settings.” The same local executor handles the on-device and cloud wand choices. Normal provider settings, including existing sharing disclosures and approval settings, still apply. ChatGPT live and Muse sessions use their own command protocols.

- Use 2–16 steps. Begin with Open and an app name. Use Tap with one unique visible label, Scroll up, Scroll down, Back, or See with an expected label. End with See.
- Use an intermediate See before a consequential step. A matching label confirms visibility only. It does not prove a transfer, purchase or submission succeeded. Avoid sensitive tasks during testing.
- An uncertain input stops execution. An interrupted See can be checked again by saying “Resume routine” within one minute in the same session. The check must succeed before any remaining steps run. Inky clears the checkpoint before dispatching input. Say “Stop” to cancel.
- To teach Inky, select **Learn from my next wand session**, demonstrate using wand voice commands, then stop sharing. Review the captured labels, add a final See and save. Typed content and manual taps are unsupported. Learning stops at unsupported or unsettled actions. Review every step before saving.

## Ordered voice requests

Choose **On this iPhone** and wait for Listening. For a sequence, repeat the verb so each requested tap is unambiguous. For example, with Calculator cleared, say “In Calculator, tap half of sixteen, then tap the square root of nine, then tap double three.” Check that the display reads 836.

Inky resolves literal button names locally. For an indirect tap, Apple Intelligence receives the current instruction and visible labels. A supported arithmetic expression provides a separate check on the proposed digit. Inky stops on a mismatch. Each tap still needs a fresh target and the current approval policy applies.

For Calculator, request up to six taps. To try repeated digits, start at zero and say “In Calculator, tap half of sixteen, then tap four plus four, then tap the square root of nine.” Check for **883**. Inky looks for the display to advance between repeated taps. If it cannot confirm progress, check the display before continuing.

For navigation, try “Open Settings, then tap General, then check About, then check Software Update.” The on-device planner uses exact visible labels for these checks. It can skip a tap when a page heading and two landmarks confirm the destination is already open. Checking Software Update leaves the row unopened.

Within a minute of a completed task, ask “How many steps?” or “What was the last number?” in the same session. Inky can recall a verified Calculator display of up to six digits. A new task replaces this brief summary.

For saved routines, use a short distinctive name. If two saved names fit what you said, Inky asks for clarification. A successful tap with uncertain screen motion can proceed to a read-only check for a new label. An unconfirmed input never triggers an automatic second tap.

## Memory and replies

Save a named preference under **Personal memory**. Say “Recall my coffee order” in a wand session or “Repeat your answer” for the last response. Inky treats memory contents as text. It does not inject them into provider prompts. Routine names, steps and preferences are stored in a file protected by iOS Data Protection. Swipe to delete a saved item. Removing it does not delete earlier replies. Keep secrets out of labels and preferences because replies can appear in history, on the Lock Screen or in shared frames.

Dynamic Island progress is brief and coalesced. Expand the Island and use **Read** for longer replies. iOS controls the available space and refresh frequency.

## Release checks

Run `swift test --jobs 2 --no-parallel` and `python3 Scripts/test-inky-benchmark.py`. The routine suite exercises 100 simulated runs across five outcomes. Use the [benchmark guide](BENCHMARK.md) for actual device trials. Include an interruption during a tap, a failed See followed by resume, duplicated labels, a sharing shortcut with the guide open, and a sustained network transition. Confirm the foreground app and final state independently.

This branch does not establish performance targets, unattended operation, arbitrary third-party App Intent access, background recording of manual touches, or App Store eligibility.
