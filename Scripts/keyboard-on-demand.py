#!/usr/bin/env python3
"""Register the virtual keyboard only around typing.

iOS hides its on-screen keyboard while a hardware keyboard is attached, and the
input loop kept one registered for the whole session. Only closing the HID
connection removes it, so the existing repair path does that after a quiet spell.
Run from the disposable build tree, after every other patch.
"""
from pathlib import Path

path = Path('Rust/DeviceHubFFI/src/protocol.rs')
text = path.read_text()
changes = [
    ('''    let mut keyboard_service_id = stage(INPUT_TIMEOUT, input_service_connection_failed(),
        universal_hid.create_keyboard_service(&KeyboardServiceConfiguration::default())).await?;
    tokio::time::sleep(Duration::from_millis(300)).await;
''', '''    // Zero means no virtual keyboard is registered.
    let mut keyboard_service_id = 0u64;
    let mut last_input = tokio::time::Instant::now();
'''),
    ('''                let keyboard = hid.create_keyboard_service(&KeyboardServiceConfiguration::default()).await.ok()?;
                tokio::time::sleep(Duration::from_millis(300)).await;
                let surface = open_probe_touch(&mut hid, &display).await.ok()?;
''', '''                let keyboard = 0u64;
                let surface = open_probe_touch(&mut hid, &display).await.ok()?;
'''),
    ('''        if repair_input {
            // Only rebuild services on this authenticated tunnel.''', '''        if keyboard_service_id != 0 && !repair_input && last_input.elapsed() >= KEYBOARD_LINGER {
            // One attempt per quiet spell. This is optional, so a failure keeps the
            // working clients and never spends the repair budget.
            last_input = tokio::time::Instant::now();
            if touch.as_ref().is_none_or(|touch| touch.contact.is_none()) && cleanup.release_plan().is_empty() {
                let detach = async {
                    let mut hid = UniversalHidServiceClient::connect_rsd(adapter, handshake).await.ok()?;
                    let surface = open_probe_touch(&mut hid, &display).await.ok()?;
                    Some((hid, surface))
                };
                tokio::select! {
                    biased;
                    _ = cancellation.changed() => break 'probe Ok(()),
                    _ = park.changed() => break 'probe Ok(()),
                    result = tokio::time::timeout(Duration::from_secs(3), detach) => {
                        // Dropping the old connection removes its keyboard, so the owner's own returns.
                        if let Ok(Some((hid, surface))) = result {
                            (universal_hid, touch) = (hid, surface);
                            keyboard_service_id = 0;
                            cleanup = InputCleanupState::default();
                        }
                    }
                }
            }
        }
        if repair_input {
            // Only rebuild services on this authenticated tunnel.'''),
    ('''                    let delivery = async {
                        match (touch.as_mut(), command) {
                            (Some(touch), ControlCommand::Touch(intent)) => touch.deliver(&mut universal_hid, intent).await,
                            (surface, other) => {
''', '''                    let typing = matches!(command, ControlCommand::Keyboard(_, _));
                    let delivery = async {
                        match (touch.as_mut(), command) {
                            (Some(touch), ControlCommand::Touch(intent)) => touch.deliver(&mut universal_hid, intent).await,
                            (surface, other) => {
                                if typing && keyboard_service_id == 0 {
                                    keyboard_service_id = universal_hid
                                        .create_keyboard_service(&KeyboardServiceConfiguration::default()).await
                                        .map_err(|error| classify_hid_error(error, "png_input"))?;
                                    tokio::time::sleep(Duration::from_millis(300)).await;
                                }
'''),
    ('''                        Ok(Ok(())) => { repairs = 0; continue; }
                        Ok(Err(failure)) if !failure.retryable => break 'probe Err(failure),
                        _ => { repair_input = true; invalidated = true; }''', '''                        Ok(Ok(())) => { repairs = 0; last_input = tokio::time::Instant::now(); continue; }
                        Ok(Err(failure)) if !failure.retryable => break 'probe Err(failure),
                        _ => { repair_input = true; invalidated = true; }'''),
    ('''async fn run_png_input_probe(''', '''/// How long the virtual keyboard stays registered after the last input.
const KEYBOARD_LINGER: Duration = Duration::from_secs(8);

async fn run_png_input_probe('''),
]
for old, new in changes:
    if text.count(old) != 1:
        raise SystemExit(f'keyboard-on-demand: expected one match for:\n{old}')
    text = text.replace(old, new)
path.write_text(text)
