import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import JSON
import NIOCore
import SQLiteSwift
import Testing
@testable import CircleProvider
@testable import CircleProviderServer

/// The shared request cases of CirclePost-Spec (CP-E10, CP-E11), copied byte-exactly
/// to vendor/circlepost-spec. Each case goes to a new provider with one active
/// Circle and an empty replay store. The field lines are handed to `handle`
/// directly, because an HTTP client may combine them.
@Suite struct RequestCaseTests {
    let file: JSONObject
    let verifier: JSONObject
    let now: Int64

    init() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../vendor/circlepost-spec/http-request-cases.json")
        file = try #require(try JSON.parse([UInt8](Data(contentsOf: url))).objectValue)
        verifier = try #require(file["verifier"]?.objectValue)
        now = try #require(verifier["now"]?.safeInteger)
    }

    func text(_ o: JSONObject, _ name: String) throws -> String { try #require(o[name]?.stringValue, "\(name)") }

    func fields(_ value: JSON?) throws -> [ProviderHeader] {
        try #require(value?.arrayValue).map { line in
            let pair = try #require(line.arrayValue)
            try #require(pair.count == 2)
            return ProviderHeader(try #require(pair[0].stringValue), try #require(pair[1].stringValue))
        }
    }

    /// The case's request: a valid request with the changes the file describes.
    func request(_ c: JSONObject) throws -> ProviderRequest {
        let base = try #require(file["requests"]?.objectValue?[try text(c, "request")]?.objectValue)
        let remove = Set(try #require(c["remove"]?.arrayValue).map { try #require($0.stringValue).lowercased() })
        var headers = try fields(base["headers"]).filter { !remove.contains($0.name.lowercased()) }
        headers += try fields(c["add"])
        if let total = c["padHeadersTo"]?.safeInteger {
            let used = headers.reduce("X-Padding".utf8.count) { $0 + $1.name.utf8.count + $1.value.utf8.count }
            headers.append(ProviderHeader("X-Padding", String(repeating: "a", count: Int(total) - used)))
        }
        var content = Ed25519StrictTests.bytes(try text(base, "contentHex"))
        if let hex = c["contentHex"]?.stringValue { content = Ed25519StrictTests.bytes(hex) }
        if let size = c["contentSize"]?.safeInteger { content = Array(repeating: UInt8(ascii: "x"), count: Int(size)) }
        let method = try text(base, "method")
        return ProviderRequest(method: method, target: try text(base, "target"), headers: headers,
                               body: method == "GET" && content.isEmpty ? nil : content)
    }

    /// A provider that holds the verifier's Circle, active and at head 41, the
    /// predecessor that the Append request names.
    func provider() async throws -> CircleProvider {
        let origin = try text(verifier, "origin"), circleID = try text(verifier, "circleID")
        let seed = Ed25519StrictTests.bytes(try text(file, "testPrivateSeedHex"))
        let alice = TestMember(memberID: try text(verifier, "memberID"), keyID: try text(verifier, "keyID"),
                               key: try Curve25519.Signing.PrivateKey(rawRepresentation: seed))
        try #require(try alice.publicKey == text(verifier, "publicKey"))
        let bob = TestMember(), clock = ManualClock(), formedAt = now - 1000
        clock.advance(formedAt - clock.now)
        let provider = try await CircleProvider(
            capabilities: try Capabilities(fixture: try fixtureBytes(), origin: origin),
            directory: NSTemporaryDirectory() + "circle-provider-test-" + UUID().uuidString, clock: { clock.now })
        await provider.useCircleIDGenerator { circleID }
        let p = try provisionBody(members: [alice, bob], issuedAt: formedAt, at: origin)
        let binding = Array("{\"formationID\":\"\(p.formationID)\",\"rosterCommitment\":\"\(p.commitment)\"}".utf8)
        let path = "/v1/formations/\(p.formationID)"
        for (r, status) in [
            (try signed(alice, now: formedAt, "PUT", path, json: p.body, at: origin), 201),
            (try signed(alice, now: formedAt, "POST", path + "/activation", json: binding, at: origin), 202),
            (try signed(bob, now: formedAt, "POST", path + "/activation", json: binding, at: origin), 200),
        ] {
            let answer = await provider.handle(r)
            try #require(answer.status == status)
        }
        let database = try #require(await provider.database)
        try await database.write { (t: SQLiteTransaction) throws(SQLiteError) in
            _ = try t.execute("DELETE FROM request_nonces", [])
            _ = try t.execute("UPDATE circles SET head_sequence=?,retention_floor=? WHERE circle_id=?",
                              [.sequence(41), .sequence(42), .text(circleID)])
        }
        clock.advance(now - formedAt)
        return provider
    }

    /// §13 also holds for the two operations without a proof, which the file
    /// does not cover: discovery and token issuance.
    @Test func messageRulesHoldWithoutAProof() async throws {
        let provider = try await makeAdmissionProvider(ManualClock(), config: try admissionConfig())
        let host = ProviderHeader("Host", "provider.example:8443")
        func answer(_ method: String, _ target: String, _ lines: [(String, String)], _ body: [UInt8]?) async throws -> String {
            let r = await provider.handle(ProviderRequest(
                method: method, target: target, headers: [host] + lines.map { ProviderHeader($0.0, $0.1) }, body: body))
            return r.status == 200 ? "200" : "\(r.status) \(try object(r)["code"]?.stringValue ?? "?")"
        }
        let invalid = "400 circlepost.invalid_request", large = "413 circlepost.payload_too_large"
        // A canonical issuance body with an old issuedAt: 403 once the message passed.
        let key = Base64.url([UInt8](repeating: 1, count: 32)), blinded = Base64.url([UInt8](repeating: 1, count: 256))
        let body = Array(#"{"attester":"x","blindedMessages":["\#(blinded)"],"evidence":{},"issuedAt":1,"tokenKeyID":"\#(key)"}"#.utf8)
        let length = String(body.count), passes = "403 circlepost.admission_rejected"
        let json = ("Content-Type", "application/json")
        let messageID = ("CirclePost-Message-ID", "m1.1796200000.YGFiY2RlZmdoaWprbG1ubw")
        let issuance: [([(String, String)], String)] = [
            ([], passes),
            ([("Content-Length", length)], passes),
            ([("Content-Length", String(body.count - 1))], invalid),
            ([("Content-Length", String(body.count + 1))], invalid),
            ([("Content-Length", "0" + length)], invalid),
            ([("Content-Length", length), ("Content-Length", length)], invalid),
            ([("Content-Length", length), ("Transfer-Encoding", "chunked")], invalid),
            ([("Transfer-Encoding", "chunked"), ("Transfer-Encoding", "chunked")], invalid),
            ([("Content-Length", "16385")], large),
            ([("Content-Length", "99999999999999999999")], large),
            ([messageID], invalid),
            ([("Trailer", "Signature")], invalid),
            ([("Content-Encoding", "identity")], invalid),
        ]
        for (lines, expected) in issuance {
            #expect(try await answer("POST", "/v1/admission/tokens", [json] + lines, body) == expected, "issuance \(lines)")
        }
        let discovery: [([(String, String)], [UInt8]?, String)] = [
            ([], nil, "200"),
            ([("Content-Length", "0")], [], "200"),
            ([("Content-Length", "2")], Array("{}".utf8), invalid),
            ([("Content-Length", "0"), ("Content-Length", "0")], [], invalid),
            ([("Transfer-Encoding", "chunked")], nil, invalid),
            ([json], nil, invalid),
            ([messageID], nil, invalid),
        ]
        for (lines, content, expected) in discovery {
            #expect(try await answer("GET", "/v1/capabilities", lines, content) == expected, "discovery \(lines)")
        }
        await provider.close()
    }

    /// Content that the HTTP parser refuses halfway is malformed, not too large.
    @Test func aBrokenMessageIsNotTooLarge() async throws {
        struct Broken: Error {}
        let provider = try await makeProvider(ProviderClock())
        func answer(_ stream: AsyncThrowingStream<ByteBuffer, any Error>) async -> Int {
            let head = HTTPRequest(method: .post, scheme: "https", authority: "provider.example:8443",
                                   path: "/v1/circles/\(randomID())/messages?atHead=1")
            return await ProviderServer.answer(Request(head: head, body: RequestBody(asyncSequence: stream)), provider: provider,
                                               authority: "provider.example:8443", listenAuthorities: ListenAuthorities()).status
        }
        #expect(await answer(AsyncThrowingStream { $0.yield(ByteBuffer(string: "ab")); $0.finish(throwing: Broken()) }) == 400)
        let tooMuch = ByteBuffer(repeating: 0, count: ProviderServer.maxBody + 1)
        #expect(await answer(AsyncThrowingStream { $0.yield(tooMuch); $0.finish() }) == 413)
        await provider.close()
    }

    /// A refused request gets the listed status and code and consumes no nonce.
    /// The others pass every check and are carried out.
    @Test func everyCaseGetsTheRequiredAnswer() async throws {
        let cases = try #require(file["cases"]?.arrayValue).map { try #require($0.objectValue) }
        #expect(cases.count == 154)
        let success = ["append": 201, "head": 200, "rotation": 201]
        for c in cases {
            let id = try text(c, "id"), provider = try await provider()
            let answer = await provider.handle(try request(c))
            let database = try #require(await provider.database)
            let nonces = try await database.read { (t: SQLiteTransaction) throws(SQLiteError) in
                try t.query("SELECT count(*) FROM request_nonces", [])[0][0]
            }
            if let status = c["status"]?.safeInteger {
                #expect(answer.status == Int(status), "\(id)")
                #expect(try object(answer)["code"]?.stringValue == text(c, "code"), "\(id)")
                #expect(nonces == .integer(0), "\(id)")
            } else {
                let kind = try text(c, "request")
                #expect(answer.status == success[kind], "\(id): \(String(decoding: answer.body, as: UTF8.self))")
                #expect(nonces == .integer(1), "\(id)")
            }
            await provider.close()
        }
    }
}
