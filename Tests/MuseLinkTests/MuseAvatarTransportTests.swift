import Foundation
import Testing
@testable import MuseLink

struct MuseAvatarTransportTests {
    @Test func ownerAndVMFenceTheCacheButRenewalDoesNot() {
        var record = MusePairingRecord(node_id: "node", access_token: "access", refresh_token: "refresh")
        let key = record.avatarKey(vm: "first")
        record.access_token = "renewed"
        record.refresh_token = "replaced"
        #expect(record.avatarKey(vm: "first") == key)
        #expect(record.avatarKey(vm: "second") != key)
        record.node_id = "replacement"
        #expect(record.avatarKey(vm: "first") != key)
        #expect(key.count == 64)
    }

    @Test func responseAndChunksShareOneLimit() throws {
        var reply = MuseAvatarReply(limit: 3)
        let start = try reply.append(.response(.init(status: 200, body: Data([1]))))
        #expect(start == nil)
        let finish = try reply.append(.bodyChunk(.init(data: Data([2,3]), endBody: true)))
        #expect(finish == Data([1,2,3]))
        var overflow = MuseAvatarReply(limit: 2)
        _ = try overflow.append(.response(.init(status: 200, body: Data([1]))))
        #expect(throws: MuseAvatarTransportError.oversized) {
            try overflow.append(.bodyChunk(.init(data: Data([2,3]), endBody: true)))
        }
    }

    @Test func rejectsIncompleteAndUnauthorizedResponses() {
        var reply = MuseAvatarReply(limit: 1024)
        #expect(throws: MuseAvatarTransportError.invalidResponse) {
            try reply.append(.bodyChunk(.init(data: Data([1]), endBody: true)))
        }
        #expect(throws: MuseAvatarTransportError.status(403)) {
            try reply.append(.response(.init(status: 403, endBody: true)))
        }
    }

    @MainActor @Test func unpairedNeverStartsAnAvatarRequest() async {
        let link = MuseLink(credentials: MuseCredentials(service: "test.avatar." + UUID().uuidString),
                            configuration: .ephemeral)
        #expect(link.avatarCacheKey == nil)
        await #expect(throws: MuseAvatarTransportError.unpaired) {
            try await link.fetchAvatar(dark: false)
        }
        #expect(link.state == .unpaired)
    }
}
