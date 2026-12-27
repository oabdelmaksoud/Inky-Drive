// Only the PID stays in this session. No screen contents or identifiers cross the bridge.
struct Foreground {
    adapter: tcp::handle::AdapterHandle,
    port: Option<u16>,
    channel: Option<ictl_ax::Session<Box<dyn idevice::ReadWrite>>>,
    last: Option<i64>,
    failures: u8,
}

/// The front app's accessibility elements, read on request. They go to the app on this phone and nowhere else.
mod ax_screen {
    use std::sync::Mutex;
    /// The request that is waiting (0 for none), the last number given out, the request the stored read answers,
    /// and that read as text.
    static STATE: Mutex<(u32, u32, u32, Vec<u8>)> = Mutex::new((0, 0, 0, Vec::new()));

    /// Asks for one read and returns its number. A newer request replaces an older one.
    #[unsafe(no_mangle)]
    pub extern "C" fn skyphone_ax_screen_request() -> u32 {
        let Ok(mut state) = STATE.lock() else { return 0 };
        state.1 = state.1.wrapping_add(1).max(1);
        state.0 = state.1;
        state.0
    }

    /// A request must not outlive its caller: a later session would read the screen unasked.
    #[unsafe(no_mangle)]
    pub extern "C" fn skyphone_ax_screen_cancel() {
        if let Ok(mut state) = STATE.lock() {
            state.0 = 0;
            state.2 = 0;
            state.3 = Vec::new();
        }
    }

    /// Copies the stored read when it fits, and returns its length. `serial` gets the request it answers, 0 for none.
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn skyphone_ax_screen_copy(out: *mut u8, capacity: usize, serial: *mut u32) -> usize {
        let Ok(state) = STATE.lock() else { return 0 };
        if !serial.is_null() { unsafe { *serial = state.2 }; }
        if !out.is_null() && capacity >= state.3.len() {
            unsafe { std::ptr::copy_nonoverlapping(state.3.as_ptr(), out, state.3.len()) };
        }
        state.3.len()
    }

    pub(super) fn wanted() -> Option<u32> { STATE.lock().ok().map(|state| state.0).filter(|id| *id != 0) }

    /// Keeps the read only for the request that started it: a cancelled or replaced one must not answer a later look.
    pub(super) fn finish(id: u32, text: String) {
        if let Ok(mut state) = STATE.lock() {
            if state.0 != id { return; }
            state.0 = 0;
            state.2 = id;
            state.3 = text.into_bytes();
        }
    }

    /// One line, so a name can't forge a second element.
    pub(super) fn plain(text: &str, most: usize) -> String {
        text.chars().map(|c| if c.is_control() || c == '\u{2028}' || c == '\u{2029}' { ' ' } else { c }).take(most).collect()
    }
}

// Input still suspends at three failures. Keep the first two suspended
// probes at the normal cadence before backing off during a longer outage.
fn foreground_retry_ms(failures: u8) -> u64 {
    if failures >= 5 { 900 } else { 250 }
}

#[cfg(test)]
#[test]
fn foreground_retry_after_suspension() {
    for failures in 0..=4 { assert_eq!(foreground_retry_ms(failures), 250); }
    for failures in 5..=u8::MAX { assert_eq!(foreground_retry_ms(failures), 900); }
}

impl Foreground {
    /// Reads the front app's elements once. First line: milliseconds, why it stopped (0 whole, 1 time, 2 count,
    /// 3 depth, 4 unreadable, 5 failed), count. Then per element, tab separated: depth, traits, XCUIElementType,
    /// flags (1 enabled, 2 visible, 4 another process's, 8 focused, 16 selected), x, y, width, height, value, name.
    async fn screen(&mut self, pid: i64, id: u32) {
        use ictl_ax::tree::trait_bit;
        use std::fmt::Write;
        let started = tokio::time::Instant::now();
        let walked = async {
            let channel = self.channel.as_ref()?;
            let root = channel.app_object_within(pid, Duration::from_millis(800)).await.ok()?;
            channel.walk_screen(root, 600, Duration::from_secs(2)).await.ok()
        }.await;
        let mut lines = String::new();
        let (count, end) = match walked {
            Some((elements, cutoff)) => {
                // A walk that ran out of time has replies still on the way.
                if cutoff == Some(ictl_ax::WalkCutoff::Timeout) { self.channel = None; }
                // Elements of another process come after the view that hosts them, with frames relative to it.
                let mut hosted_from: Option<usize> = None;
                let mut typed_from: Option<usize> = None;
                for element in &elements {
                    if hosted_from.is_some_and(|depth| element.depth <= depth) { hosted_from = None; }
                    if typed_from.is_some_and(|depth| element.depth <= depth) { typed_from = None; }
                    let hosted = hosted_from.is_some() || element.remote || (element.pid() != 0 && element.pid() != pid);
                    // The outermost host counts: leaving an inner one is still inside it.
                    if element.traits & trait_bit::REMOTE_HOST != 0 && hosted_from.is_none() { hosted_from = Some(element.depth); }
                    // What the owner typed stays where it is: never a field's own text, nor the pieces of text inside it.
                    let inside = typed_from.is_some();
                    let typed = element.traits & (trait_bit::TEXT_FIELD | trait_bit::SEARCH_FIELD) != 0
                        || matches!(element.xc_type, 45 | 49 | 50 | 52);
                    if typed && typed_from.is_none() { typed_from = Some(element.depth); }
                    // A value is passed on only for what is known to hold a state, not text: switches and sliders.
                    let stateful = element.traits & (trait_bit::SWITCH | trait_bit::ADJUSTABLE) != 0
                        || matches!(element.xc_type, 12 | 33 | 40 | 41);
                    let flags = u8::from(element.enabled) | u8::from(element.visible) << 1 | u8::from(hosted) << 2
                        | u8::from(element.focused) << 3 | u8::from(element.selected) << 4;
                    let frame = element.frame.filter(|f| [f.0, f.1, f.2, f.3].iter().all(|v| v.is_finite()))
                        .map(|f| format!("{:.1}\t{:.1}\t{:.1}\t{:.1}", f.0, f.1, f.2, f.3)).unwrap_or_else(|| "\t\t\t".into());
                    let _ = writeln!(lines, "{}\t{}\t{}\t{}\t{}\t{}\t{}", element.depth, element.traits, element.xc_type, flags, frame,
                        if stateful && !typed && !inside { ax_screen::plain(&element.value, 80) } else { String::new() },
                        if inside { String::new() } else { ax_screen::plain(&element.label, 200) });
                }
                (elements.len(), match cutoff {
                    None => 0,
                    Some(ictl_ax::WalkCutoff::Timeout) => 1,
                    Some(ictl_ax::WalkCutoff::ElementLimit) => 2,
                    Some(ictl_ax::WalkCutoff::DepthLimit) => 3,
                    Some(ictl_ax::WalkCutoff::Unreadable) => 4,
                })
            }
            None => {
                // A failed walk can leave late replies on this connection.
                self.channel = None;
                (0, 5)
            }
        };
        ax_screen::finish(id, format!("{}\t{}\t{}\n{}", started.elapsed().as_millis(), end, count, lines));
    }

    async fn read(&mut self, port: u16) -> Option<i64> {
        let budget = Duration::from_millis(800);
        if self.channel.is_none() {
            let stream: Box<dyn idevice::ReadWrite> = Box::new(self.adapter.connect(port).await.ok()?);
            self.channel = Some(ictl_ax::Session::connect(stream, budget).await.ok()?);
        }
        let pid = self.channel.as_ref()?.frontmost_app_within(budget).await.ok()?.pid;
        (pid > 0).then_some(pid)
    }

    // Keep this future alive across captures. Retry the read channel independently
    // of HID. A sustained outage after a successful bind suspends input.
    async fn next_change(mut self) -> (Self, bool) {
        let Some(port) = self.port else { return std::future::pending().await };
        loop {
            if self.last.is_some() || self.failures != 0 {
                tokio::time::sleep(Duration::from_millis(foreground_retry_ms(self.failures))).await;
            }
            let result = tokio::time::timeout(Duration::from_millis(1100), self.read(port)).await;
            if let Ok(Some(pid)) = result {
                let changed = self.last.replace(pid).is_some_and(|old| old != pid);
                let restored = self.failures >= 3;
                self.failures = 0;
                if changed || restored { return (self, true); }
                // Never before a change is reported: nothing watches the front app during the read.
                if let Some(id) = ax_screen::wanted() { self.screen(pid, id).await; }
            } else {
                self.channel = None;
                self.failures = self.failures.saturating_add(1);
                if self.failures == 3 && self.last.is_some() { return (self, false); }
            }
        }
    }
}

async fn stage_text(adapter: &mut tcp::handle::AdapterHandle, handshake: &mut RsdHandshake,
                    id: u64, text: &str) -> Result<(), ()> {
    use idevice::core_device::{DataInclusionPolicy, PasteboardServiceClient, GENERAL_PASTEBOARD};
    use tokio::time::{sleep, timeout};
    let mut board = PasteboardServiceClient::connect_rsd(adapter, handshake).await.map_err(|_| ())?;
    let old = board.get_with_policy(GENERAL_PASTEBOARD, DataInclusionPolicy::Threshold(4 * 1024 * 1024))
        .await.map_err(|_| ())?;
    let revision = old.change_count.ok_or(())?;
    if !old.can_restore() { return Err(()); }
    // Reading rich items can take time. Abandon a stale snapshot before writing.
    let head = board.get_with_policy(GENERAL_PASTEBOARD, DataInclusionPolicy::AllPromised)
        .await.map_err(|_| ())?;
    if head.change_count != Some(revision) || quick_launch::skydive_launch_poll(id, false) != 0 {
        return Err(());
    }
    board.set_text(text, GENERAL_PASTEBOARD).await.map_err(|_| ())?;
    let current = board.get_with_policy(GENERAL_PASTEBOARD, DataInclusionPolicy::Threshold(8192))
        .await.map_err(|_| ())?;
    if !current.owns_paste(revision, text) { return Err(()); }

    // Swift retains the request through key-up, including on cancellation.
    // Keep this worker serialized until the target has had time to consume V.
    quick_launch::finish(id, 1);
    let _ = timeout(Duration::from_secs(2), async {
        while quick_launch::skydive_launch_poll(id, false) == 1 {
            sleep(Duration::from_millis(20)).await;
        }
    }).await;
    sleep(Duration::from_millis(350)).await;
    let latest = board.get_with_policy(GENERAL_PASTEBOARD, DataInclusionPolicy::Threshold(8192))
        .await.map_err(|_| ())?;
    if latest.owns_paste(revision, text) {
        board.restore_items(&old).await.map_err(|_| ())?;
    }
    Ok(())
}

// A single universal HID report with both bits can type a literal "v" on iOS.
// Use distinct Indigo edges and always attempt release, even on a partial write.
async fn paste_chord(hid: &mut IndigoHidClient<Box<dyn idevice::ReadWrite>>) -> Result<(), PublicFailure> {
    const COMMAND: u64 = 0xe3;
    const V: u64 = 0x19;
    modifier_chord(hid, COMMAND, V).await
}

// iOS can also interpret simultaneous Shift+8 as just 8. Keep modifier
// edges outside the key edges, and attempt both releases after errors.
async fn modifier_chord(hid: &mut IndigoHidClient<Box<dyn idevice::ReadWrite>>, modifier: u64, key: u64) -> Result<(), PublicFailure> {
    async fn edge(hid: &mut IndigoHidClient<Box<dyn idevice::ReadWrite>>, usage: u64, state: ButtonState) -> Result<(), PublicFailure> {
        tokio::time::timeout(Duration::from_millis(180), hid.send_keyboard(usage, state))
            .await.map_err(|_| input_service_connection_failed())?
            .map_err(|error| classify_hid_error(error, "keyboard_input"))
    }
    let pressed = edge(hid, modifier, ButtonState::Down).await;
    let typed = if pressed.is_ok() {
        let down = edge(hid, key, ButtonState::Down).await;
        if modifier == 0xe1 && down.is_ok() {
            tokio::time::sleep(Duration::from_millis(12)).await;
        }
        let up = edge(hid, key, ButtonState::Up).await;
        down.and(up)
    } else { pressed };
    let released = edge(hid, modifier, ButtonState::Up).await;
    // Indigo and the ordinary keyboard service have separate delivery queues.
    // Give iOS a release interval before the next plain key (notably * then 8,
    // which share a usage). Do not change the Command-V path or replay input.
    if modifier == 0xe1 && released.is_ok() && typed.is_ok() {
        tokio::time::sleep(Duration::from_millis(32)).await;
    }
    typed.and(released)
}

#[cfg(test)]
mod clipboard_tests {
    use idevice::core_device::{PasteboardEntry, PasteboardItem, PasteboardPayload, PasteboardSnapshot};

    fn sample() -> PasteboardSnapshot {
        let uti = "public.utf8-plain-text".to_string();
        PasteboardSnapshot {
            pasteboard_name: None,
            change_count: Some(42),
            items: vec![PasteboardItem {
                index: 0,
                types: vec![uti.clone()],
                data: vec![PasteboardEntry {
                    uti,
                    payload: PasteboardPayload::Inline("Café 👋".as_bytes().to_vec()),
                }],
            }],
        }
    }

    #[test]
    fn only_restore_our_exact_write() {
        let mut board = sample();
        assert!(board.owns_paste(41, "Café 👋"));
        assert!(!board.owns_paste(41, "another copy"));
        assert!(!board.owns_paste(40, "Café 👋"));
        assert!(!board.owns_paste(i64::MAX, "Café 👋"));
        board.change_count = Some(43); // A second copy, even of the identical text.
        assert!(!board.owns_paste(41, "Café 👋"));
        board.change_count = None;
        assert!(!board.owns_paste(41, "Café 👋"));
        assert!(!board.can_restore());
    }

    #[test]
    fn keep_every_representation_or_decline_before_writing() {
        let mut board = sample();
        board.items.clear();
        assert!(board.can_restore());
        board.items = sample().items;
        board.items[0].types.push("public.png".into());
        assert!(!board.can_restore());
        board.items[0].data.push(PasteboardEntry {
            uti: "public.png".into(),
            payload: PasteboardPayload::Inline(vec![0, 1, 2]),
        });
        assert!(board.can_restore());
        board.items[0].data[1].payload = PasteboardPayload::Promised { size: None };
        assert!(!board.can_restore());
        board.items[0].data[1].payload = PasteboardPayload::Inline(vec![0; 4194304]);
        assert!(!board.can_restore());
    }
}
