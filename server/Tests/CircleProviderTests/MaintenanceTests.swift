import Foundation
import ServiceLifecycle
import SQLiteSwift
import Testing
@testable import CircleProvider
@testable import CircleProviderServer

/// CP-RT-001 §4 and §5: cleanup without any request to the Circle.
@Suite struct MaintenanceTests {
    /// An active Circle of two members with one message.
    func activeCircle(_ provider: CircleProvider, now: Int64) async throws -> (circleID: String, alice: TestMember, bob: TestMember) {
        let alice = TestMember(), bob = TestMember()
        let p = try provisionBody(members: [alice, bob], issuedAt: now)
        let circleID = try await provision(provider, p, creator: alice, now: now)
        let binding = Array("{\"formationID\":\"\(p.formationID)\",\"rosterCommitment\":\"\(p.commitment)\"}".utf8)
        for m in [alice, bob] {
            _ = await provider.handle(try signed(m, now: now, "POST", "/v1/formations/\(p.formationID)/activation", json: binding))
        }
        let r = await provider.handle(try signed(alice, now: now, "POST", "/v1/circles/\(circleID)/messages?atHead=0",
                                                 octets: Array("hi".utf8), messageID: "m1.\(now).\(randomID())"))
        try #require(r.status == 201)
        return (circleID, alice, bob)
    }

    @Test func anIdleCircleLosesItsExpiredMessagesOnly() async throws {
        let clock = ProviderClock()
        let provider = try await makeProvider(clock)
        let circle = try await activeCircle(provider, now: clock.now)
        #expect(try await provider.maintain() == MaintenanceReport())
        #expect(try await provider.overview().circles.first?.retainedMessages == 1)
        clock.advance(provider.capabilities.offer.retentionSeconds)
        #expect(try await provider.maintain() == MaintenanceReport(expiredMessages: 1))
        // Inactivity never closes a Circle, and the head stays.
        let left = try #require(try await provider.overview().circles.first)
        #expect(left.circleID == circle.circleID && left.state == "active")
        #expect(left.retainedMessages == 0 && left.headSequence == 1 && left.retentionFloor == 2)
        await provider.close()
    }

    @Test func aClosedCircleIsRetiredAndFreesItsSlot() async throws {
        let clock = ProviderClock()
        let fixture = try fixtureText { $0.replacingOccurrences(of: "\"maxLiveCircles\": 100", with: "\"maxLiveCircles\": 1") }
        let provider = try await makeProvider(clock, fixture: fixture)
        let circle = try await activeCircle(provider, now: clock.now)
        let r = await provider.handle(try signed(circle.alice, now: clock.now, "POST", "/v1/circles/\(circle.circleID)/leave"))
        #expect(r.status == 200)
        // The survivor keeps reading until the window ends.
        clock.advance(provider.capabilities.offer.retentionSeconds - 60)
        #expect(try await provider.maintain().retiredCircles == 0)
        #expect(await provider.handle(try signed(circle.bob, now: clock.now, "GET", "/v1/circles/\(circle.circleID)/head")).status == 200)
        // That read's nonce is live for a while; then nothing remains.
        clock.advance(400)
        #expect(try await provider.maintain().retiredCircles == 1)
        #expect(try await provider.overview().circles.isEmpty)
        _ = try await activeCircle(provider, now: clock.now)
        await provider.close()
    }

    @Test func openingTheStoreRunsOverdueCleanup() async throws {
        let clock = ProviderClock()
        let provider = try await makeProvider(clock)
        let alice = TestMember(), bob = TestMember()
        let pending = try provisionBody(members: [alice, bob], issuedAt: clock.now)
        _ = try await provision(provider, pending, creator: alice, now: clock.now)
        // The deadline ends the formation; its terminal answers last 300 s more.
        clock.advance(86400)
        try await provider.restart()
        #expect(try await provider.overview().circles.map(\.formationOutcome) == ["expired"])
        clock.advance(301)
        try await provider.restart()
        #expect(try await provider.overview().circles.isEmpty)
        await provider.close()
    }

    @Test func aFaultyCircleDoesNotStopTheOthers() async throws {
        let clock = ProviderClock()
        let provider = try await makeProvider(clock)
        let broken = try await activeCircle(provider, now: clock.now)
        let healthy = try await activeCircle(provider, now: clock.now)
        // A hole in front of the retained log: the floor names no row.
        let database = try #require(await provider.database)
        try await database.write { (t: SQLiteTransaction) throws(SQLiteError) in
            _ = try t.execute("UPDATE messages SET sequence=7 WHERE circle_id=?", [.text(broken.circleID)])
        }
        clock.advance(provider.capabilities.offer.retentionSeconds)
        #expect(try await provider.maintain() == MaintenanceReport(expiredMessages: 1, faultyCircles: 1))
        let retained = Dictionary(uniqueKeysWithValues: try await provider.overview().circles.map { ($0.circleID, $0.retainedMessages) })
        #expect(retained == [broken.circleID: 1, healthy.circleID: 0])
        await provider.close()
    }

    @Test(.timeLimit(.minutes(1))) func theServiceRepeatsUntilShutdown() async throws {
        let provider = try await makeProvider(ProviderClock())
        let (runs, sink) = AsyncStream.makeStream(of: Bool.self)
        let service = MaintenanceService(provider: provider, interval: .milliseconds(5), report: { result in
            sink.yield((try? result.get()) != nil)
        })
        let group = ServiceGroup(configuration: .init(services: [.init(service: service)], logger: ProviderServer.quietLogger))
        let task = Task { try await group.run() }
        var iterator = runs.makeAsyncIterator()
        for _ in 0..<3 { #expect(await iterator.next() == true) }
        await group.triggerGracefulShutdown()
        // Whether a service may simply return is up to the group; it must end.
        _ = await task.result
        await provider.close()
    }
}
