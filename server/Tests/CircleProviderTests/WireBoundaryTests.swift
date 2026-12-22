import Foundation
import JSON
import SQLiteSwift
import Testing
@testable import CircleProvider

/// The shared boundary values of CirclePost-Spec (CP-E09), copied byte-exactly
/// to vendor/circlepost-spec. Every group runs against the code that serves
/// requests, most of them as whole requests.
@Suite struct WireBoundaryTests {
    let cases: JSONObject

    init() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../vendor/circlepost-spec/wire-boundaries.json")
        cases = try #require(try JSON.parse([UInt8](Data(contentsOf: url))).objectValue)
    }

    /// One case: missing members and wrong types fail the test.
    struct Case {
        var o: JSONObject
        var id: String { o["id"]?.stringValue ?? "?" }
        func text(_ name: String) throws -> String { try #require(o[name]?.stringValue, "\(id) \(name)") }
        func bool(_ name: String) throws -> Bool { try #require(o[name]?.booleanValue as Bool?, "\(id) \(name)") }
        func int(_ name: String) throws -> Int64 { try #require(o[name]?.safeInteger, "\(id) \(name)") }
        /// nil for JSON null only.
        func optionalText(_ name: String) throws -> String? { try isNull(name) ? nil : text(name) }
        func optionalInt(_ name: String) throws -> Int64? { try isNull(name) ? nil : int(name) }
        func isNull(_ name: String) throws -> Bool {
            if case .null = try #require(o[name], "\(id) \(name)") { return true }
            return false
        }
    }

    func group(_ name: String, count: Int) throws -> [Case] {
        let items = try #require(cases[name]?.arrayValue).map { Case(o: try #require($0.objectValue)) }
        #expect(items.count == count, "\(name)")
        return items
    }

    /// An active Circle of two on a provider whose clock then moves to `now`.
    struct Fixture {
        var provider: CircleProvider
        var clock: ManualClock
        var circleID: String
        var alice: TestMember
        var bob: TestMember

        /// Sets the log to `head` and `floor`, with one small row for each
        /// retained sequence.
        func setLog(head: UInt64, floor: UInt64) async throws {
            let database = try #require(await provider.database)
            let c = SQLiteValue.text(circleID), now = clock.now, sender = alice.memberID
            let count = head + 1 - floor
            try await database.write { (t: SQLiteTransaction) throws(SQLiteError) in
                _ = try t.execute("DELETE FROM messages WHERE circle_id=?", [c])
                for i in 0..<count {
                    _ = try t.execute("INSERT INTO messages VALUES (?,?,?,?,?,'x',?)",
                                      [c, .sequence(floor + i), .text(sender), .text("test-\(i)"), .blob([1]), .integer(now)])
                }
                _ = try t.execute("""
                    UPDATE circles SET head_sequence=?,retention_floor=?,retained_message_count=?,retained_payload_bytes=? WHERE circle_id=?
                    """, [.sequence(head), .sequence(floor), .integer(Int64(count)), .integer(Int64(count)), c])
            }
        }
    }

    /// The latest second a formation can start (its deadline and 601 s fit).
    static let lastFormation: Int64 = 253_402_213_798

    func fixture(now: Int64, formedAt: Int64? = nil, retention: Int64 = 7_776_000) async throws -> Fixture {
        let formedAt = formedAt ?? max(0, min(now - 1000, Self.lastFormation))
        let clock = ManualClock()
        clock.advance(formedAt - clock.now)
        let text = try fixtureText { $0.replacingOccurrences(of: "\"minimumRetentionSeconds\": 7776000",
                                                             with: "\"minimumRetentionSeconds\": \(retention)") }
        let capabilities = try Capabilities(fixture: text, origin: origin)
        #expect(capabilities.offer.retentionSeconds == retention)
        let provider = try await CircleProvider(
            capabilities: capabilities, directory: NSTemporaryDirectory() + "circle-provider-test-" + UUID().uuidString,
            clock: { clock.now })
        let alice = TestMember(), bob = TestMember()
        let p = try provisionBody(members: [alice, bob], issuedAt: formedAt)
        let circleID = try await provision(provider, p, creator: alice, now: formedAt)
        let binding = Array("{\"formationID\":\"\(p.formationID)\",\"rosterCommitment\":\"\(p.commitment)\"}".utf8)
        for (m, status) in [(alice, 202), (bob, 200)] {
            let r = await provider.handle(try signed(m, now: formedAt, "POST", "/v1/formations/\(p.formationID)/activation", json: binding))
            try #require(r.status == status)
        }
        clock.advance(now - formedAt)
        return Fixture(provider: provider, clock: clock, circleID: circleID, alice: alice, bob: bob)
    }

    func append(_ f: Fixture, atHead: String, messageID: String? = nil) async throws -> ProviderResponse {
        let now = f.clock.now
        return await f.provider.handle(try signed(
            f.alice, now: now, "POST", "/v1/circles/\(f.circleID)/messages?atHead=\(atHead)", octets: Array("hi".utf8),
            messageID: messageID ?? "m1.\(now).\(randomID())"))
    }

    // MARK: - Representations

    /// `head` is the domain of the atHead parameter, `cursor` that of after.
    /// The server receives neither a sequence nor a floor; it writes them.
    @Test func decimalStrings() throws {
        for c in try group("decimalStrings", count: 34) {
            let text = try c.text("text"), id = randomID()
            let atHead = try? Routing.classify(method: "POST", target: "/v1/circles/\(id)/messages?atHead=\(text)")
            let after = try? Routing.classify(method: "GET", target: "/v1/circles/\(id)/messages?after=\(text)")
            #expect(try (atHead != nil) == c.bool("head"), "\(c.id)")
            #expect(try (after != nil) == c.bool("cursor"), "\(c.id)")
            if let atHead { #expect(String(atHead.atHead) == text) }
            if let after {
                #expect(String(after.after) == text)
                // The store keeps the value and its place in the order.
                #expect(SequenceColumn.decode(SequenceColumn.encode(after.after)) == after.after)
                #expect(after.after == 0 || SequenceColumn.encode(after.after - 1) < SequenceColumn.encode(after.after))
            }
        }
    }

    @Test func jsonIntegers() throws {
        let p = try provisionBody(members: [TestMember(), TestMember()], issuedAt: 1_796_200_000)
        let body = String(decoding: p.body, as: UTF8.self)
        #expect(Formation.canonicalProvisionShape(p.body))
        for c in try group("jsonIntegers", count: 17) {
            let token = try c.text("token")
            let value = try? StrictJSON.parse(Array("{\"n\":\(token)}".utf8)).objectValue?["n"]?.safeInteger
            #expect(try (value != nil) == c.bool("integer"), "\(c.id)")
            if let value { #expect(String(value) == token) }
            // A UTC second as a formation descriptor carries it.
            let changed = body.replacingOccurrences(of: "\"issuedAt\":1796200000", with: "\"issuedAt\":\(token)")
            #expect(changed != body)
            #expect(try Formation.canonicalProvisionShape(Array(changed.utf8)) == c.bool("utcSecond"), "\(c.id)")
        }
    }

    /// The server writes RFC 3339 strings and never reads one, so the refused
    /// spellings only have to differ from what it writes.
    @Test func utcStrings() throws {
        for c in try group("utcStrings", count: 34) {
            guard let second = try c.optionalInt("second") else { continue }
            #expect(try Syntax.isoSecond(second) == c.text("text"), "\(c.id)")
        }
    }

    @Test func signatureTimes() throws {
        let route = try Routing.classify(method: "GET", target: "/v1/circles/\(randomID())/head")
        for c in try group("signatureTimes", count: 15) {
            let input = try "sig=(\"@method\" \"@target-uri\" \"circlepost-member-id\");created=\(c.int("created"));expires=\(c.int("expires"))"
                + ";keyid=\"\(randomID())\";nonce=\"\(randomID())\";tag=\"circlepost-v1\""
            let p = SignatureParameters(input, route: route)
            let valid = try p.map {
                SignedRequest(route: route, memberID: "", keyID: $0.keyID, nonce: $0.nonce, createdAt: $0.createdAt,
                              expiresAt: $0.expiresAt, messageID: nil, body: [], signature: [], signatureBase: [])
                    .validTime(try c.int("now"))
            } ?? false
            #expect(try valid == c.bool("valid"), "\(c.id)")
        }
    }

    // MARK: - Fetch

    @Test func fetchLimits() async throws {
        let f = try await fixture(now: 1_796_200_000)
        try await f.setLog(head: 120, floor: 1)
        for c in try group("fetchLimits", count: 14) {
            let r = await f.provider.handle(try signed(
                f.bob, now: f.clock.now, "GET", "/v1/circles/\(f.circleID)/messages?after=0&limit=\(c.text("text"))"))
            if let rows = try c.optionalInt("rows") {
                #expect(r.status == 200, "\(c.id)")
                #expect(try object(r)["messages"]?.arrayValue?.count == Int(rows), "\(c.id)")
            } else {
                #expect(r.status == 400 && r.problemCode == "circlepost.invalid_request", "\(c.id)")
            }
        }
        await f.provider.close()
    }

    @Test func fetchCursors() async throws {
        let f = try await fixture(now: 1_796_200_000)
        for c in try group("fetchCursors", count: 18) {
            let head = try #require(UInt64(try c.text("head"))), floor = try #require(UInt64(try c.text("retentionFloor")))
            try await f.setLog(head: head, floor: floor)
            let r = await f.provider.handle(try signed(
                f.bob, now: f.clock.now, "GET", "/v1/circles/\(f.circleID)/messages?after=\(c.text("after"))"))
            #expect(try r.status == Int(c.int("status")) && r.problemCode == c.optionalText("code"), "\(c.id): \(r.status)")
            let body = try object(r)
            if r.status == 200 {
                #expect(try body["messages"]?.arrayValue?.first?.objectValue?["sequence"]?.stringValue == c.optionalText("firstSequence"), "\(c.id)")
                #expect(try body["headAtRead"]?.stringValue == c.text("head"), "\(c.id)")
                #expect(try body["retentionFloorAtRead"]?.stringValue == c.text("retentionFloor"), "\(c.id)")
            }
            if r.status == 410 { #expect(try body["requestedCursor"]?.stringValue == c.text("after"), "\(c.id)") }
        }
        await f.provider.close()
    }

    // MARK: - Append

    @Test func appendPositions() async throws {
        for c in try group("appendPositions", count: 13) {
            let f = try await fixture(now: try c.int("now"), retention: try c.int("retentionSeconds"))
            let head = try #require(UInt64(try c.text("head")))
            try await f.setLog(head: head, floor: head + 1)
            let r = try await append(f, atHead: try c.text("atHead"))
            #expect(try r.status == Int(c.int("status")) && r.problemCode == c.optionalText("code"), "\(c.id): \(r.status)")
            if r.status == 201 { #expect(try object(r)["sequence"]?.stringValue == c.optionalText("sequence"), "\(c.id)") }
            // The stored log passes the audit of a restart, and is readable.
            try await f.provider.restart()
            let read = await f.provider.handle(try signed(f.bob, now: f.clock.now, "GET", "/v1/circles/\(f.circleID)/head"))
            #expect(read.status == 200, "\(c.id)")
            #expect(try object(read)["head"]?.stringValue == (try c.optionalText("sequence") ?? c.text("head")), "\(c.id)")
            await f.provider.close()
        }
    }

    @Test func messageIDs() async throws {
        for c in try group("messageIDs", count: 19) {
            let f = try await fixture(now: try c.int("now"))
            let r = try await append(f, atHead: "0", messageID: try c.text("messageID"))
            #expect(try r.status == Int(c.int("status")) && r.problemCode == c.optionalText("code"), "\(c.id): \(r.status)")
            await f.provider.close()
        }
    }

    // MARK: - Deadlines

    @Test func deadlines() async throws {
        for c in try group("deadlines", count: 10) {
            let start = try c.int("start"), seconds = try c.int("seconds"), deadline = try c.optionalInt("deadline")
            let r: ProviderResponse, kind = try c.text("kind")
            var written: String?
            switch kind {
            case "retention":
                let f = try await fixture(now: start, retention: seconds)
                r = try await append(f, atHead: "0")
                // The deadline is not on the wire; storedAt is.
                written = Syntax.isoSecond(start + seconds)
                await f.provider.close()
            case "formation":
                let f = try await fixture(now: start, formedAt: start - 1000)
                let p = try provisionBody(members: [f.alice, f.bob], issuedAt: start)
                r = await f.provider.handle(try signed(f.alice, now: start, "PUT", "/v1/formations/\(p.formationID)", json: p.body))
                if r.status == 201 { written = Syntax.isoSecond(try #require(try object(r)["expiresAt"]?.safeInteger)) }
                await f.provider.close()
            case "rotation":
                let f = try await fixture(now: start), next = TestMember()
                let body = Array("{\"algorithm\":\"ed25519\",\"publicKey\":\"\(next.publicKey)\"}".utf8)
                r = await f.provider.handle(try signed(
                    f.alice, now: start, "PUT",
                    "/v1/circles/\(f.circleID)/members/\(f.alice.memberID)/authorization-key-rotations/\(next.keyID)", json: body))
                if r.status == 201 { written = try object(r)["expiresAt"]?.stringValue }
                await f.provider.close()
            case "leave-receipt":
                // The first Leave also needs the retention window after the
                // closure, so the receipt alone decides only for the second.
                let f = try await fixture(now: start - 300, retention: 86461), leave = "/v1/circles/\(f.circleID)/leave"
                #expect(await f.provider.handle(try signed(f.alice, now: f.clock.now, "POST", leave)).status == 200)
                f.clock.advance(300)
                r = await f.provider.handle(try signed(f.bob, now: start, "POST", leave))
                if r.status == 200 { written = Syntax.isoSecond(try #require(try object(r)["receiptExpiresAt"]?.safeInteger)) }
                await f.provider.close()
            default:
                Issue.record("unknown kind \(kind)")
                continue
            }
            if let deadline {
                #expect(r.status == 200 || r.status == 201, "\(c.id): \(r.status)")
                #expect(written == Syntax.isoSecond(deadline), "\(c.id)")
            } else {
                #expect(r.status == 503 && r.problemCode == "circlepost.delivery_service_unavailable", "\(c.id): \(r.status)")
            }
        }
    }

    @Test func retentionExpiry() async throws {
        for c in try group("retentionExpiry", count: 8) {
            let storedAt = try c.int("storedAt")
            let f = try await fixture(now: storedAt, retention: try c.int("retentionSeconds"))
            #expect(try await append(f, atHead: "0").status == 201, "\(c.id)")
            f.clock.advance(try c.int("now") - storedAt)
            try await f.provider.maintain()
            let circle = try #require(try await f.provider.overview().circles.first)
            #expect(try circle.retainedMessages == (c.bool("retained") ? 1 : 0), "\(c.id)")
            #expect(try circle.retentionFloor == (c.bool("retained") ? 1 : 2), "\(c.id)")
            await f.provider.close()
        }
    }

    // MARK: - Store

    /// A version 5 store kept sequences as they are; its Circles go on.
    @Test func aVersion5StoreKeepsItsLog() async throws {
        let directory = NSTemporaryDirectory() + "circle-provider-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let old = try await SQLiteDatabase.open(SQLiteConfiguration(path: directory + "/" + Store.fileName),
                                                migrations: Array(Store.migrations.prefix(5)))
        let ids = (0..<2).map { _ in (circle: randomID(), formation: randomID()) }, member = randomID()
        try await old.write { (t: SQLiteTransaction) throws(SQLiteError) in
            for (i, id) in ids.enumerated() {
                let c = SQLiteValue.text(id.circle), f = SQLiteValue.text(id.formation), m = SQLiteValue.text(member)
                _ = try t.execute("INSERT INTO circle_records VALUES (?,?,'reserved')", [f, c])
                _ = try t.execute("UPDATE circle_records SET phase='committed' WHERE circle_id=?", [c])
                // One active Circle with rows 4...5, one closed without rows.
                _ = try t.execute("""
                    INSERT INTO circles(circle_id,circle_state,formation_id,formation_profile,creator_member_id,formation_issued_at,
                      formation_expires_at,formation_outcome,formation_context_commitment,roster_commitment,formation_descriptor_jcs,
                      provision_jcs,head_sequence,retention_floor,closed_at,final_head,retained_message_count,retained_payload_bytes,created_at)
                    VALUES (?,?,?,'p',?,0,86400,'activated','c','r',x'00',x'00',5,?,?,?,?,?,1000)
                    """, i == 0 ? [c, .text("active"), f, m, .integer(4), .null, .null, .integer(2), .integer(2)]
                                : [c, .text("closed"), f, m, .integer(6), .integer(1000), .integer(5), .integer(0), .integer(0)])
                _ = try t.execute("INSERT INTO members VALUES (?,?,'k','active')", [c, m])
            }
            for n in 4...5 {
                _ = try t.execute("INSERT INTO messages VALUES (?,?,?,?,x'01','d',1000)",
                                  [.text(ids[0].circle), .integer(Int64(n)), .text(member), .text("m\(n)")])
            }
        }
        await old.close()
        let provider = try await CircleProvider(capabilities: try Capabilities(fixture: try fixtureBytes(), origin: origin),
                                                directory: directory, clock: { 2000 })
        // The audit compares the converted counters with the converted rows.
        #expect(try await provider.maintain() == MaintenanceReport())
        let circles = Dictionary(uniqueKeysWithValues: try await provider.overview().circles.map { ($0.circleID, $0) })
        let active = try #require(circles[ids[0].circle]), closed = try #require(circles[ids[1].circle])
        #expect(active.headSequence == 5 && active.retentionFloor == 4 && active.finalHead == nil && active.retainedMessages == 2)
        #expect(closed.headSequence == 5 && closed.retentionFloor == 6 && closed.finalHead == 5)
        #expect(active.members.count == 1)
        await provider.close()
    }
}
