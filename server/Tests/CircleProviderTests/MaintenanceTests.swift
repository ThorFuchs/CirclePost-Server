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

    /// CP-RT-001 §2, CP-BR-001 §4: a clock that went back serves nothing,
    /// changes nothing, and is remembered across restarts.
    @Test func aClockThatWentBackFailsClosed() async throws {
        let clock = ManualClock()
        let directory = NSTemporaryDirectory() + "circle-provider-test-" + UUID().uuidString
        let capabilities = try Capabilities(fixture: try fixtureBytes(), origin: origin)
        func open() async throws -> CircleProvider {
            try await CircleProvider(capabilities: capabilities, directory: directory, clock: { clock.now })
        }
        var provider = try await open()
        let circle = try await activeCircle(provider, now: clock.now)
        let head = "/v1/circles/\(circle.circleID)/head"
        let good = clock.now
        for reopened in [false, true] {
            clock.advance(-10)
            if reopened {
                await provider.close()
                provider = try await open()
            }
            let now = clock.now
            var r = await provider.handle(try signed(circle.alice, now: now, "GET", head))
            #expect(r.status == 503 && r.problemCode == "circlepost.delivery_service_unavailable")
            r = await provider.handle(try signed(circle.alice, now: now, "POST", "/v1/circles/\(circle.circleID)/messages?atHead=1",
                                                 octets: Array("no".utf8), messageID: "m1.\(now).\(randomID())"))
            #expect(r.status == 503)
            // A new formation is refused as well.
            let carol = TestMember(), dave = TestMember()
            let p = try provisionBody(members: [carol, dave], issuedAt: now)
            r = await provider.handle(try signed(carol, now: now, "PUT", "/v1/formations/\(p.formationID)", json: p.body))
            #expect(r.status == 503)
            // Without a valid proof the answer does not depend on it, and discovery has no time.
            #expect(await provider.handle(try signed(carol, now: now, "GET", head)).status == 401)
            let discovery = ProviderRequest(method: "GET", target: "/v1/capabilities",
                                            headers: [ProviderHeader("Host", "provider.example:8443")], body: nil)
            #expect(await provider.handle(discovery).status == 200)
            await #expect(throws: ClockRegression.self) { try await provider.maintain() }
            #expect(try await provider.overview().circles.map(\.headSequence) == [1])
            // Caught up: the same second is enough.
            clock.advance(good - now)
            #expect(await provider.handle(try signed(circle.alice, now: good, "GET", head)).status == 200)
        }
        await provider.close()
    }

    @Test func aClockThatWentBackStopsTokenIssuance() async throws {
        let clock = ManualClock()
        let provider = try await makeAdmissionProvider(clock, config: try admissionConfig())
        let wallet = try await discoveredWallet(provider)
        #expect(await provider.handle(issuance(try wallet.body([try wallet.blind()], issuedAt: clock.now))).status == 200)
        clock.advance(-1)
        #expect(await provider.handle(issuance(try wallet.body([try wallet.blind()], issuedAt: clock.now))).status == 503)
        await provider.close()
    }

    /// CP-RL-001 §4: counters are compared with the rows on restart and
    /// maintenance; a Circle that differs is not served, the others are.
    @Test(arguments: [
        "UPDATE circles SET retained_payload_bytes=retained_payload_bytes+1 WHERE circle_id=?",
        "UPDATE circles SET retained_message_count=0, retained_payload_bytes=0 WHERE circle_id=?",
        "UPDATE messages SET sequence=7 WHERE circle_id=?",
        "UPDATE messages SET stored_at=stored_at+1000 WHERE circle_id=?",
        "DELETE FROM messages WHERE circle_id=?",
    ]) func anInconsistentCircleIsNotServed(damage: String) async throws {
        let clock = ManualClock()
        let provider = try await CircleProvider(
            capabilities: try Capabilities(fixture: try fixtureBytes(), origin: origin),
            directory: NSTemporaryDirectory() + "circle-provider-test-" + UUID().uuidString, clock: { clock.now })
        let broken = try await activeCircle(provider, now: clock.now)
        let healthy = try await activeCircle(provider, now: clock.now)
        let database = try #require(await provider.database)
        try await database.write { (t: SQLiteTransaction) throws(SQLiteError) in
            _ = try t.execute(damage, [.text(broken.circleID)])
        }
        try await provider.restart()
        func head(_ circle: (circleID: String, alice: TestMember, bob: TestMember), as member: TestMember) async throws -> Int {
            await provider.handle(try signed(member, now: clock.now, "GET", "/v1/circles/\(circle.circleID)/head")).status
        }
        #expect(try await head(broken, as: broken.alice) == 503)
        #expect(try await head(broken, as: healthy.alice) == 401)
        #expect(try await head(healthy, as: healthy.alice) == 200)
        #expect(try await provider.maintain().faultyCircles == 1)
        await provider.close()
    }

    @Test func aVersion4StoreStartsFromItsLatestTime() async throws {
        let directory = NSTemporaryDirectory() + "circle-provider-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let old = try await SQLiteDatabase.open(SQLiteConfiguration(path: directory + "/" + Store.fileName),
                                                migrations: Array(Store.migrations.prefix(4)))
        let clock = ManualClock()
        try await old.write { (t: SQLiteTransaction) throws(SQLiteError) in
            _ = try t.execute("INSERT INTO request_nonces VALUES ('c','m','k','n',?,?)", [.integer(clock.now + 300), .integer(clock.now)])
        }
        await old.close()
        let provider = try await CircleProvider(capabilities: try Capabilities(fixture: try fixtureBytes(), origin: origin),
                                                directory: directory, clock: { clock.now })
        clock.advance(-1)
        await #expect(throws: ClockRegression.self) { try await provider.maintain() }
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
