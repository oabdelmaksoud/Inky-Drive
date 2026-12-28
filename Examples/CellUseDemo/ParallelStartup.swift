import UIKit

/// One explicit Start owns both tasks. Never send pixels or enable input here.
@MainActor final class ParallelStartup {
    struct PickerDismissed: Error {}

    private var phone: Task<Void, Error>?
    private var picker: Task<Void, Error>?
    private var capture: LiveDisplayCapture?
    private var dismissed = false

    private func beginSharing(_ onRouteReady: @MainActor () -> Void) {
        guard picker == nil, !Task.isCancelled else { return }
        let screen = LiveDisplayCapture()
        capture = screen
        StartTrace.note("parallel sharing requested")
        picker = Task {
            do {
                try await screen.prepareForLiveSession()
                StartTrace.note("parallel sharing approved")
            } catch {
                if !Task.isCancelled {
                    dismissed = true
                    phone?.cancel()
                }
                throw error
            }
        }
        onRouteReady()
    }

    private func cancel() {
        phone?.cancel()
        picker?.cancel()
        capture?.close()
    }

    func prepare(_ model: ProbeModel, confirmSwitch: @escaping @MainActor () async -> Bool,
                 onRouteReady: @escaping @MainActor () -> Void) async throws -> LiveDisplayCapture {
        let phone = Task {
            // Discovery follows the VPN prompt. Never present two system sheets at once.
            try await model.restorePhone(confirmSwitch: confirmSwitch) { _ in
                self.beginSharing(onRouteReady)
            }
            try Task.checkCancellation()
            StartTrace.note("parallel phone ready")
            // A parked or already-ready session can skip discovery entirely.
            beginSharing(onRouteReady)
        }
        self.phone = phone
        defer {
            cancel()
            self.phone = nil
            picker = nil
        }
        do {
            return try await withTaskCancellationHandler {
                try await phone.value
                try Task.checkCancellation()
                guard let picker, let capture, let id = model.session?.id else {
                    throw GlideReconnectError.unavailable
                }
                let route = model.localConnection.manualStartGeneration
                try await picker.value
                try Task.checkCancellation()
                // The initial frame can go stale while the picker is showing.
                guard capture.usable, await model.stillReady(), capture.usable,
                      model.session?.id == id, !model.backgrounded, !model.closing,
                      model.localConnection.manualStartGeneration == route else {
                    throw GlideReconnectError.unavailable
                }
                try Task.checkCancellation()
                self.capture = nil // ownership passes to the caller
                return capture
            } onCancel: {
                phone.cancel()
                Task { @MainActor in self.cancel() }
            }
        } catch {
            if dismissed && !Task.isCancelled { throw PickerDismissed() }
            throw error
        }
    }
}
