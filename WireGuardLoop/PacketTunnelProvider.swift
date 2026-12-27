import CellUseTunnel
import Darwin
import Foundation
@preconcurrency import NetworkExtension
import os

final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    // There is one native worker per extension process. Serialize all starts,
    // packet-flow operations and stops, even across provider instances.
    private static let queue = DispatchQueue(label: "SkyMuse.WireGuard.packet-flow")
    private static let receiver = OSAllocatedUnfairLock<(@Sendable (Data) -> Void)?>(initialState: nil)
    private var generation: UUID?

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        let completion = StartCompletion(completionHandler)
        Self.queue.async { [self] in
            let config = TunnelConfiguration.standard
            guard let tunnel = self.protocolConfiguration as? NETunnelProviderProtocol,
                  let values = tunnel.providerConfiguration,
                  values["cellUseTunnelVersion"] as? String == "1",
                  values["interfaceAddress"] as? String == config.interfaceAddress,
                  values["deviceAddress"] as? String == config.deviceAddress else {
                completion.call(TunnelError.invalidConfiguration)
                return
            }
            guard self.generation == nil, Self.receiver.withLock({ $0 == nil }) else {
                completion.call(TunnelError.operationInProgress)
                return
            }
            guard smwg_embedded_start({ bytes, length in
                // Rust lends the buffer only until this callback returns.
                // Never wait on the provider queue here. Stop joins this worker.
                guard let bytes, (20...1500).contains(length) else { return }
                let receive = PacketTunnelProvider.receiver.withLock { $0 }
                receive?(Data(bytes: bytes, count: length))
            }) else {
                completion.call(TunnelError.connectionStopped)
                return
            }

            let id = UUID()
            self.generation = id
            Self.receiver.withLock { receiver in
                receiver = { [weak self] packet in
                    PacketTunnelProvider.queue.async { [weak self] in
                        guard let self, self.generation == id else { return }
                        if !self.packetFlow.writePackets([packet], withProtocols: [NSNumber(value: AF_INET)]) {
                            self.fail()
                        }
                    }
                }
            }
            let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: config.deviceAddress)
            let mask = "255.255.255.255"
            let ipv4 = NEIPv4Settings(addresses: [config.interfaceAddress], subnetMasks: [mask])
            ipv4.includedRoutes = [NEIPv4Route(destinationAddress: config.deviceAddress, subnetMask: mask)]
            ipv4.excludedRoutes = [.default()]
            settings.ipv4Settings = ipv4
            settings.mtu = 1500
            self.setTunnelNetworkSettings(settings) { error in
                Self.queue.async {
                    guard self.generation == id else {
                        completion.call(TunnelError.connectionStopped)
                        return
                    }
                    if let error {
                        self.stopWorker()
                        completion.call(error)
                        return
                    }
                    self.readPackets(id)
                    completion.call(nil)
                }
            }
        }
    }

    private func readPackets(_ id: UUID) {
        packetFlow.readPackets { packets, families in
            Self.queue.async {
                guard self.generation == id else { return }
                for (packet, family) in zip(packets, families) where family.int32Value == AF_INET {
                    let sent = packet.withUnsafeBytes {
                        smwg_embedded_send($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
                    }
                    // Unsupported packets and transient queue pressure are
                    // packet drops. Only a stopped worker ends the tunnel.
                    if !sent && !smwg_embedded_running() {
                        self.fail()
                        return
                    }
                }
                self.readPackets(id)
            }
        }
    }

    private func fail() {
        stopWorker()
        cancelTunnelWithError(TunnelError.packetWriteFailed)
    }

    private func stopWorker() {
        guard generation != nil else { return }
        generation = nil
        Self.receiver.withLock { $0 = nil }
        smwg_embedded_stop()
    }

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        let completion = StopCompletion(completionHandler)
        Self.queue.async {
            self.stopWorker()
            completion.call()
        }
    }
}

// Transfer legacy NetworkExtension completion blocks to the serial queue once.
private final class StartCompletion: @unchecked Sendable {
    let call: (Error?) -> Void
    init(_ call: @escaping (Error?) -> Void) { self.call = call }
}

private final class StopCompletion: @unchecked Sendable {
    let call: () -> Void
    init(_ call: @escaping () -> Void) { self.call = call }
}
