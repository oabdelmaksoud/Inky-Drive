#if DEBUG && SKYMUSE_WG_CHECK
import MuseLink
import SwiftUI
import Synchronization

// This check never opens a VPN or sends packets to the system network stack.
private enum ProbePackets {
    static let received = Mutex(Set<Int>())

    static func packet(_ index: Int, reply: Bool) -> [UInt8] {
        let local: [UInt8] = [10, 7, 1, 1], peer: [UInt8] = [10, 7, 0, 1]
        var bytes: [UInt8] = [0x45, 0, 0, 30, 0, 0, 0, 0, 64, 17, 0, 0]
        bytes += reply ? peer + local : local + peer
        var sum = 0
        for i in stride(from: 0, to: 20, by: 2) {
            sum += Int(bytes[i]) * 256 + Int(bytes[i + 1])
        }
        while sum > 65535 { sum = (sum & 65535) + (sum >> 16) }
        bytes[10] = ~UInt8(sum >> 8)
        bytes[11] = ~UInt8(sum & 255)
        bytes += [195, 80, 195, 81, 0, 10, 0, 0, UInt8(index >> 8), UInt8(index & 255)]
        return bytes
    }

    static let receive: @convention(c) (UnsafePointer<UInt8>?, Int) -> Void = { address, length in
        guard let address, length == 30 else { return }
        let index = Int(address[28]) * 256 + Int(address[29])
        guard index < 360, UnsafeBufferPointer(start: address, count: length).elementsEqual(packet(index, reply: true)) else { return }
        received.withLock { _ = $0.insert(index) }
    }
}

struct WireGuardCheck: View {
    @State private var status = "Starting…"

    var body: some View {
        VStack(spacing: 18) {
            Text("Inky diagnostics").font(.title2.bold())
            Text("Local WireGuard packets · 90 seconds")
            Text(status).monospacedDigit()
            Text("No VPN, screen sharing or phone actions.").font(.footnote)
        }
        .padding().multilineTextAlignment(.center)
        .task { await runPackets() }
    }

    private func runPackets() async {
        let wasDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = wasDisabled }
        ProbePackets.received.withLock { $0.removeAll() }
        guard smwg_embedded_start(ProbePackets.receive) else {
            status = "Couldn’t start the packet check."
            StartTrace.note("wgcheck start failed")
            return
        }
        defer { smwg_embedded_stop() }
        StartTrace.note("wgcheck started")
        let start = ContinuousClock.now
        var sent = 0
        for i in 0..<360 {
            let packet = ProbePackets.packet(i, reply: false)
            if smwg_embedded_send(packet, packet.count) { sent += 1 }
            do { try await Task.sleep(until: start + .milliseconds(250 * (i + 1)), clock: .continuous) }
            catch { StartTrace.note("wgcheck stopped"); return }
            let count = ProbePackets.received.withLock { $0.count }
            status = "\((i + 1) / 4)s · \(count) returned / \(sent) sent"
            if (i + 1).isMultiple(of: 40) {
                StartTrace.note("wgcheck seconds=\((i + 1) / 4) sent=\(sent) received=\(count)")
            }
        }
    }
}
#endif
