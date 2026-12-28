import Foundation
import Observation
#if os(iOS)
import AVFAudio
#endif

/// Keep the current conversation and its input alive. A reply that has lost
/// its beginning must not start speaking halfway through when music stops.
@MainActor @Observable final class MediaQuiet {
    private(set) var active = false
    @ObservationIgnored private var mutedReply = false
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var transition: ((Bool) -> Void)?
    @ObservationIgnored private let otherAudio: () -> Bool

    init(otherAudio: @escaping () -> Bool) { self.otherAudio = otherAudio }

    #if os(iOS)
    convenience init() {
        self.init { AVAudioSession.sharedInstance().isOtherAudioPlaying }
    }
    #endif

    func start(onChange: @escaping (Bool) -> Void) {
        stop()
        transition = onChange
        refresh()
        // The system's secondary audio notification is foreground-only and
        // misses mixable players. Keep checking while another app is in front.
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard !Task.isCancelled, self != nil else { return }
                self?.refresh()
            }
        }
    }

    func refresh() {
        guard let transition else { return }
        let playing = otherAudio()
        guard playing != active else { return }
        active = playing
        if playing { mutedReply = true }
        transition(playing)
    }

    func beginReply() {
        refresh()
        mutedReply = active
    }

    var permitsSpeech: Bool { transition != nil && !active && !mutedReply }

    func stop() {
        monitor?.cancel()
        monitor = nil
        transition = nil
        active = false
        mutedReply = false
    }
}
