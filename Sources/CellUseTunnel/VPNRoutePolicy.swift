/// A decision belongs only to one connect attempt and the interfaces seen then.
/// No provider names, addresses or device identifiers leave the controller.
struct VPNRoutePolicy {
    private let approved: Set<UInt32>

    /// Unlike switch approval, a reused route requires the exact same set
    /// of companion interfaces before and after a short settling interval.
    struct ReusedRoute {
        private let companions: Set<UInt32>

        init?(active: Set<UInt32>, own: UInt32) {
            guard own != 0, active.contains(own) else { return nil }
            companions = active.subtracting([own])
        }

        @MainActor
        func permitsResume(observed: Set<UInt32>, current: () throws -> Set<UInt32>,
                           physicalPeer: () -> Bool, eligible: () -> Bool) async throws -> Bool {
            try Task.checkCancellation()
            guard !observed.isEmpty, observed == companions, eligible() else { return false }
            try await Task.sleep(for: .milliseconds(250))
            try Task.checkCancellation()
            return try eligible() && current() == companions && physicalPeer()
        }
    }

    /// Decide before probing a foreign interface or accessing VPN preferences.
    static func canReuseSharedRoute(requireOwnProvider: Bool, embedded: Bool,
                                    configuration: TunnelConfiguration) throws -> Bool {
        if requireOwnProvider && !embedded { throw TunnelError.invalidConfiguration }
        return !requireOwnProvider && configuration == .standard
    }

    /// A freshly loaded profile can still be reasserting, and a retiring
    /// interface can outlive the VPN. Give an apparent conflict one bounded
    /// recheck. Never reuse an earlier user's decision for a later attempt.
    @MainActor
    static func resolve(candidates: @MainActor () throws -> Set<UInt32>,
                        reuse: @MainActor () async throws -> Bool,
                        resumeSelected: @MainActor (Set<UInt32>) async throws -> Bool = { _ in false },
                        confirm: @MainActor () async -> Bool) async throws -> Self? {
        try Task.checkCancellation()
        if try await reuse() { return nil }
        let initial = try candidates()
        if !initial.isEmpty {
            try await Task.sleep(for: .milliseconds(250))
            if try await reuse() { return nil }
            try Task.checkCancellation()
            if try candidates() == initial, try await resumeSelected(initial) { return nil }
        }
        return try await authorize(candidates(), confirm: confirm)
    }

    @MainActor
    static func authorize(_ candidates: Set<UInt32>,
                          confirm: @MainActor () async -> Bool) async throws -> Self {
        try Task.checkCancellation()
        if !candidates.isEmpty {
            guard await confirm() else { throw CancellationError() }
            try Task.checkCancellation()
        }
        return Self(approved: candidates)
    }

    func permits(_ current: Set<UInt32>) -> Bool {
        current.isSubset(of: approved)
    }
}
