# How Inky controls an iPhone

[Overview](../README.md) · [Build guide](BUILD.md) · [Security](SECURITY.md)

The assistant chooses an action. Inky checks whether the screen and control session are still usable, then delivers the input through the paired phone connection. A local packet tunnel keeps this connection on the iPhone.

```mermaid
flowchart TD
    A[Voice request] --> B{Selected assistant}
    B --> C[ChatGPT live session]
    B --> D[Muse gadget link]
    C --> F[GlideLive]
    D --> G[MusePhone]
    F --> H[Session and screen checks]
    G --> H
    H --> I[Paired Device Hub connection]
    I --> J[iPhone display]
    J --> K[Shared frames and paired screenshots]
    K --> H
```

## Session paths

- [ParallelStartup](../Examples/CellUseDemo/ParallelStartup.swift) coordinates the screen sharing prompt, phone connection and assistant preparation. Before passing the capture to the assistant, it checks that the phone session and network route still match and that the app is in the foreground.
- [GlideLive](../Examples/CellUseDemo/GlideLive.swift) connects ChatGPT over WebRTC. It tracks the active screen, sends frames and checks for a visible response to an action. Local button protection and OpenAI confirmation checks are separate.
- [MuseLive](../Examples/CellUseDemo/MuseLive.swift) owns the Muse session lifecycle. [MusePhone](../Examples/CellUseDemo/MusePhone.swift) handles commands, screen reading and action review. [MuseLink](../Sources/MuseLink) contains pairing, message handling, action planning and provider logic.
- [CellUse](../Sources/CellUse) defines phone actions and delivery checks. [CellUseRuntime](../Runtime/Sources/CellUseRuntime) connects those operations to Device Hub. The [packet tunnel extension](../Templates/EmbeddedTunnel) uses [CellUseTunnel](../Sources/CellUseTunnel).
- [SkydiveActivity](../Examples/SkydiveActivity) presents Live Activity status and replies on supported devices.

## Screen freshness

[LiveDisplayCapture](../Examples/CellUseDemo/LiveDisplayCapture.swift) timestamps each screen sample. One image can be encoding while the newest waiting image replaces older queued work. The original timestamp follows the image through encoding. A surface change clears pending images.

The [native frame bridge](../Patches/live-frame.patch) checks dimensions and the active session before accepting a shared image. Paired screenshots remain available when the live stream is quiet. A change of foreground app can temporarily suspend touch.

For ChatGPT, [SkydiveRenderer](../Examples/CellUseDemo/SkydiveRenderer.swift) compares new samples with the pre-action screen. Launches and scrolling can settle while a small region continues animating. Taps use a stricter check. If evidence is insufficient, Inky waits for a new observation instead of repeating the gesture.

## Verification

[GlideDiagnostics](../Examples/CellUseDemo/GlideDiagnostics.swift) counts offered and consumed frames separately. A frame offered by Swift may expire before the native layer consumes it. Check accepted actions, timeouts, gap duration and interruptions together. See the [device test notes](VERIFICATION.md).

For historical context, the [original build plan](BUILD-PLAN.md) and [port map](PORT-MAP.md) document the initial investigation. Current setup instructions live in the [build guide](BUILD.md).
