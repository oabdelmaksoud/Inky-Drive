import Foundation
import Testing
@testable import MuseLink

private final class StubServer: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = "{}"
    nonisolated(unsafe) static var requests = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests += 1
        guard Self.status > 0 else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Suite(.serialized) struct MuseLinkTests {
    let record = MusePairingRecord(node_id: "n", access_token: "a", refresh_token: "hatch_refresh:r")
    let link: MuseLink

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        link = MuseLink(credentials: MuseCredentials(service: "test.skymuse.never-saved"), configuration: configuration)
        StubServer.requests = 0
    }

    @Test func warmingAndQueuedCommandsCannotInheritPhoneAccess() async throws {
        #expect(link.commandAtReceipt() == nil)
        var calls = [String]()
        link.onCommand = { _, _ in calls.append("first"); return .ok() }
        let queued = try #require(link.commandAtReceipt())
        link.onCommand = nil
        #expect(link.commandAtReceipt() == nil)
        link.onCommand = { _, _ in calls.append("second"); return .ok() }
        let stale = await queued(.health, 1)
        #expect(!stale.succeeded && calls.isEmpty)
        let current = try #require(link.commandAtReceipt())
        let fresh = await current(.health, 1)
        #expect(fresh.succeeded && calls == ["second"])
    }

    @Test func onlyARealRefusalEndsThePairing() async {
        for (status, refused) in [(401, true), (403, true), (400, true), (500, false), (429, false), (0, false)] {
            StubServer.status = status
            let result = await link.renew(record)
            if case .refused = result { #expect(refused, "\(status)") } else { #expect(!refused, "\(status)") }
        }
    }

    @Test func aRefreshTokenIsSpentOnce() async {
        StubServer.status = 200
        StubServer.body = #"{"payload":{"access_token":"a2","refresh_token":"r2"}}"#
        async let first = link.renew(record)
        async let second = link.renew(record)
        for result in await [first, second] {
            guard case .renewed(let next) = result else { Issue.record("not renewed"); continue }
            #expect(next.access_token == "a2" && next.refresh_token == "r2" && next.node_id == "n")
        }
        #expect(StubServer.requests == 1)
    }

    @Test func aNewPairingDoesNotJoinAnOldRenewal() async {
        StubServer.status = 200
        StubServer.body = #"{"access_token":"a2","refresh_token":"r2"}"#
        async let old = link.renew(record)
        async let new = link.renew(MusePairingRecord(node_id: "n", access_token: "b", refresh_token: "hatch_refresh:other"))
        _ = await (old, new)
        #expect(StubServer.requests == 2)
    }

    @Test func aStrangeCodeIsNotAPairing() {
        #expect(throws: MuseCommandError.self) { try link.pair(scanned: "https://example.com") }
        #expect(throws: MuseCommandError.self) { try link.pair(scanned: #"{"node_id":"n","access_token":"","refresh_token":"r"}"#) }
        #expect(!link.paired && link.state == .unpaired)
        #expect(MuseCredentials.decode(#"{"node_id":"n","access_token":"a","refresh_token":"r"}"#) != nil)
    }

    @Test func aCodeCannotNameItsOwnServer() throws {
        let code = #"{"node_id":"n","access_token":"a","refresh_token":"r","api_url_v2":"https://evil.example","noise_host":"evil.example"}"#
        let record = try #require(MuseCredentials.decode(code))
        #expect(MuseServerHosts.apiRoot(record.api_url_v2) == MuseBLEConstants.defaultAPIBase)
        #expect(MuseServerHosts.noiseHost(record.noise_host) == MuseBLEConstants.defaultNoiseHost)
    }

    @Test func aLargePictureIsLeftOut() throws {
        let big = MuseReply.ok(["texts": [["text": "A"]], "data_base64": String(repeating: "A", count: 300_000)])
        let sent = MuseSession.result("7", big)
        let payload = try #require(sent["payload"] as? [String: Any])
        #expect(sent["id"] as? String == "7" && sent["method"] as? String == "link.result" && sent["ok"] as? Bool == true)
        #expect(payload["data_base64"] == nil && payload["image_omitted"] != nil && payload["texts"] != nil)
        #expect(try MuseControlFraming.encode(sent).count < MuseControlFraming.maxControlMessageBytes)
    }
}

@MainActor @Suite struct MuseCommandQueueTests {
    final class Log { var lines: [String] = [] }

    @Test func runsOneAtATimeInOrder() async {
        let queue = MuseCommandQueue(), log = Log()
        await withCheckedContinuation { finished in
            for i in 1...3 {
                queue.add(limit: 30, work: { _ in
                    log.lines.append("start \(i)")
                    try? await Task.sleep(for: .milliseconds(20))
                    log.lines.append("end \(i)")
                    return .ok()
                }, done: { _ in if i == 3 { finished.resume() } })
            }
        }
        #expect(log.lines == ["start 1", "end 1", "start 2", "end 2", "start 3", "end 3"])
    }

    @Test func aLateCommandIsNotCarriedOut() async {
        let queue = MuseCommandQueue(), log = Log()
        var clock = 0.0
        let reply = await withCheckedContinuation { finished in
            queue.add(limit: 30, now: { clock }, work: { _ in clock = 40; return .ok() }, done: { _ in })
            queue.add(limit: 30, now: { clock }, work: { _ in log.lines.append("tapped"); return .ok() },
                      done: { finished.resume(returning: $0) })
        }
        #expect(!reply.succeeded && log.lines.isEmpty)
    }

    @Test func aCommandLearnsHowLongMuseStillWaits() async {
        let queue = MuseCommandQueue()
        var clock = 0.0
        let left = await withCheckedContinuation { finished in
            queue.add(limit: 120, now: { clock }, work: { _ in clock = 50; return .ok() }, done: { _ in })
            queue.add(limit: 120, now: { clock }, work: { finished.resume(returning: $0); return .ok() }, done: { _ in })
        }
        #expect(left == 70)
    }

    @Test func stopCancelsTheRunningCommandAndDropsTheRest() async throws {
        let queue = MuseCommandQueue(), log = Log()
        queue.add(limit: 30, work: { _ in
            do { try await Task.sleep(for: .seconds(5)) } catch { log.lines.append("cancelled") }
            return .ok()
        }, done: { _ in log.lines.append("answered") })
        queue.add(limit: 30, work: { _ in log.lines.append("second"); return .ok() }, done: { _ in log.lines.append("answered") })
        try await Task.sleep(for: .milliseconds(50))
        queue.close()
        queue.add(limit: 30, work: { _ in log.lines.append("third"); return .ok() }, done: { _ in })
        try await Task.sleep(for: .milliseconds(100))
        #expect(log.lines == ["cancelled"])
    }
}
