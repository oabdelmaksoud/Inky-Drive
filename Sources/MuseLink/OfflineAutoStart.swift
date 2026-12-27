/// Decides when the start without Wi-Fi goes on by itself: phone control is connected once the phone is offline,
/// and the session starts once it is back online. A network that is only passing through doesn't count.
public struct OfflineAutoStart: Equatable, Sendable {
    public enum Network: Sendable { case wifi, cellular, offline, unknown }
    public enum Step: Sendable { case connect, start }

    /// How many looks in a row must agree.
    static let steady = 2
    private let step: Step
    private var last: Network?
    private var count = 0

    public init(_ step: Step) { self.step = step }

    /// True once, when it is time to go on. Looking further starts the count again.
    public mutating func sees(_ network: Network) -> Bool {
        count = network == last ? count + 1 : 1
        last = network
        guard suits(network), count >= Self.steady else { return false }
        (last, count) = (nil, 0)
        return true
    }

    private func suits(_ network: Network) -> Bool {
        switch step {
        case .connect: network == .offline || network == .wifi
        case .start: network == .cellular || network == .wifi
        }
    }
}
