import _CryptoExtras
import Crypto
import Foundation
import JSON
import Synchronization
import Testing
@testable import CircleProvider

// MARK: - CP-CA-001 test client

/// A test clock that moves only when told to, so the time-window checks do
/// not depend on where a run falls relative to a second boundary.
final class ManualClock: Sendable {
    private let value = Mutex<Int64>(Int64(Date().timeIntervalSince1970))
    var now: Int64 { value.withLock { $0 } }
    func advance(_ seconds: Int64) { value.withLock { $0 += seconds } }
}

let vectors = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Vectors")
let enrollmentSecret: [UInt8] = (0..<32).map { UInt8($0) }

/// Writes an admission configuration with the RFC 9578 issuer key and one
/// enrollment token, and returns its path.
func admissionConfig(required: [String] = ["provision"], tokensPerDay: Int = 20, newCirclesPerHour: Int = 1000,
                     notAfter: Int64 = 4_102_444_800, revoked: Bool = false) throws -> String {
    let directory = NSTemporaryDirectory() + "circle-admission-" + UUID().uuidString
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let hash = Base64.url(Array(SHA256.hash(data: enrollmentSecret)))
    let config = """
        {"required":[\(required.map { "\"\($0)\"" }.joined(separator: ","))],"attesters":["enrollment-token"],
         "issuerKeys":[{"privateKey":"\(vectors.appendingPathComponent("admission-rfc9578-issuer.pem").path)","notAfter":\(notAfter)}],
         "issuance":{"maxTokensPerRequest":4,"tokensPerCredentialPerDay":\(tokensPerDay),"requestsPerMinute":600},
         "newCirclesPerHour":\(newCirclesPerHour),
         "enrollmentTokens":[{"sha256":"\(hash)","revoked":\(revoked)}]}
        """
    let path = directory + "/admission.json"
    try Data(config.utf8).write(to: URL(fileURLWithPath: path))
    return path
}

func makeAdmissionProvider(_ clock: ManualClock, config: String) async throws -> CircleProvider {
    let capabilities = try Capabilities(fixture: try fixtureBytes(), origin: origin,
                                        admission: try AdmissionConfiguration(file: config))
    return try await CircleProvider(capabilities: capabilities,
                                    directory: NSTemporaryDirectory() + "circle-provider-test-" + UUID().uuidString,
                                    clock: { clock.now })
}

/// A client wallet in miniature: RFC 9578 §6.1 blinding and §6.3 finalization
/// with swift-crypto, independent of the server code paths.
struct TestWallet {
    let publicKey: _RSA.BlindSigning.PublicKey<SHA384>
    let tokenKeyID: [UInt8]
    let challengeDigest: [UInt8]

    init(spki: [UInt8], authority: String) throws {
        // swift-crypto reads rsaEncryption keys: re-wrap the PKCS#1 key the
        // RSASSA-PSS SubjectPublicKeyInfo carries (its last 270 octets).
        publicKey = try _RSA.BlindSigning.PublicKey(derRepresentation: Array(spki.suffix(270)),
                                                    parameters: .RSABSSA_SHA384_PSS_Deterministic)
        tokenKeyID = Array(SHA256.hash(data: spki))
        let name = Array(authority.utf8)
        let length = [UInt8(name.count >> 8), UInt8(name.count & 0xff)]
        challengeDigest = Array(SHA256.hash(data: [0, 2] + length + name + [0] + length + name))
    }

    struct Pending {
        var input: [UInt8]
        var blinding: _RSA.BlindSigning.BlindingResult
    }

    func blind() throws -> Pending {
        let nonce = (0..<32).map { _ in UInt8.random(in: 0...255) }
        let input = [0, 2] + nonce + challengeDigest + tokenKeyID
        return Pending(input: input, blinding: try publicKey.blind(publicKey.prepare(input)))
    }

    func finalize(_ pending: Pending, _ blindSignature: [UInt8]) throws -> String {
        let signature = try publicKey.finalize(_RSA.BlindSigning.BlindSignature(rawRepresentation: blindSignature),
                                               for: publicKey.prepare(pending.input),
                                               blindingInverse: pending.blinding.inverse)
        return Base64.url(pending.input + Array(signature.rawRepresentation))
    }

    /// The canonical issuance body for `pending`.
    func body(_ pending: [Pending], issuedAt: Int64, attester: String = "enrollment-token",
              token: [UInt8] = enrollmentSecret) throws -> [UInt8] {
        try StrictJSON.canonical(StrictJSON.object([
            ("attester", .string(attester)), ("issuedAt", .number(JSONNumber(integer: issuedAt))),
            ("tokenKeyID", .string(Base64.url(tokenKeyID))),
            ("blindedMessages", .array(pending.map { .string(Base64.url(Array($0.blinding.blindedMessage))) })),
            ("evidence", try StrictJSON.object([("token", .string(Base64.url(token)))])),
        ]))
    }
}

func issuance(_ body: [UInt8], contentType: String = "application/json") -> ProviderRequest {
    ProviderRequest(method: "POST", target: "/v1/admission/tokens",
                    headers: [ProviderHeader("Host", "provider.example:8443"), ProviderHeader("Content-Type", contentType),
                              ProviderHeader("Content-Length", String(body.count))],
                    body: body)
}

func withToken(_ request: ProviderRequest, _ token: String?) -> ProviderRequest {
    var r = request
    if let token { r.headers.append(ProviderHeader("CirclePost-Admission-Token", token)) }
    return r
}

/// Discovers the advertised key and obtains `count` tokens.
func obtainTokens(_ provider: CircleProvider, _ count: Int, now: Int64) async throws -> [String] {
    let wallet = try await discoveredWallet(provider)
    let pending = try (0..<count).map { _ in try wallet.blind() }
    let r = await provider.handle(issuance(try wallet.body(pending, issuedAt: now)))
    #expect(r.status == 200)
    let signatures = try #require(try object(r)["blindSignatures"]?.arrayValue)
    return try zip(pending, signatures).map { try wallet.finalize($0, try #require(Base64.canonicalURL($1.stringValue!, count: 256))) }
}

func discoveredWallet(_ provider: CircleProvider) async throws -> TestWallet {
    let r = await provider.handle(ProviderRequest(method: "GET", target: "/v1/capabilities",
                                                  headers: [ProviderHeader("Host", "provider.example:8443")], body: nil))
    let admission = try #require(try object(r)["clientAdmission"]?.objectValue)
    let key = try #require(admission["issuerKeys"]?.arrayValue?.first?.objectValue)
    return try TestWallet(spki: try #require(Base64.canonicalURL(key["publicKey"]!.stringValue!, count: 342)),
                          authority: "provider.example:8443")
}

// MARK: - Tests

@Suite struct ClientAdmissionTests {
    @Test func discoveryAdvertisesTheRFC9578Key() async throws {
        let provider = try await makeAdmissionProvider(ManualClock(), config: try admissionConfig())
        let r = await provider.handle(ProviderRequest(method: "GET", target: "/v1/capabilities",
                                                      headers: [ProviderHeader("Host", "provider.example:8443")], body: nil))
        let root = try object(r)
        #expect(root["supportedOptionalFeatures"]?.arrayValue?.compactMap(\.stringValue) == ["client-admission"])
        let admission = try #require(root["clientAdmission"]?.objectValue)
        #expect(admission.members.map(\.key.string) == ["profile", "required", "attesters", "tokenType", "issuerKeys",
                                                         "issuance", "newCirclesPerHour"])
        #expect(admission["profile"]?.stringValue == "circlepost-client-admission-v1")
        #expect(admission["tokenType"]?.safeInteger == 2)
        let key = try #require(admission["issuerKeys"]?.arrayValue?.first?.objectValue)
        // The RSASSA-PSS SubjectPublicKeyInfo is byte for byte RFC 9578's pkI.
        let pkI = try String(contentsOf: vectors.appendingPathComponent("admission-rfc9578-issuer-spki.hex"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let spki = try #require(Base64.canonicalURL(key["publicKey"]!.stringValue!, count: pkI.utf8.count / 2))
        #expect(spki.map { String(format: "%02x", $0) }.joined() == pkI)
        #expect(key["tokenKeyID"]?.stringValue == Base64.url(Array(SHA256.hash(data: spki))))
        // Without configuration, neither the capability nor the endpoint exists.
        let plain = try await makeProvider(ProviderClock())
        let d = try object(await plain.handle(ProviderRequest(method: "GET", target: "/v1/capabilities",
                                                              headers: [ProviderHeader("Host", "provider.example:8443")], body: nil)))
        #expect(d["clientAdmission"] == nil)
        let none = await plain.handle(issuance(Array("{}".utf8)))
        #expect(none.status == 404 && none.problemCode == "circlepost.resource_not_found")
    }

    @Test func issuanceChecksAndBounds() async throws {
        let clock = ManualClock()
        let provider = try await makeAdmissionProvider(clock, config: try admissionConfig(tokensPerDay: 6))
        let wallet = try await discoveredWallet(provider)
        let now = clock.now
        let pending = try (0..<4).map { _ in try wallet.blind() }
        let body = try wallet.body(pending, issuedAt: now)
        var r = await provider.handle(issuance(body))
        #expect(r.status == 200)
        let response = try object(r)
        #expect(response.members.map(\.key.string) == ["tokenKeyID", "blindSignatures"])
        let signatures = try #require(response["blindSignatures"]?.arrayValue)
        #expect(signatures.count == 4)
        // Each signature finalizes and verifies against the advertised key.
        for (p, s) in zip(pending, signatures) {
            _ = try wallet.finalize(p, try #require(Base64.canonicalURL(s.stringValue!, count: 256)))
        }
        // The same request again: replayed digest.
        r = await provider.handle(issuance(body))
        #expect(r.status == 403 && r.problemCode == "circlepost.admission_rejected")
        // 4 of 6 issued today: 4 more would exceed the day bound, rejected whole.
        r = await provider.handle(issuance(try wallet.body(try (0..<4).map { _ in try wallet.blind() }, issuedAt: now)))
        #expect(r.status == 429 && r.problemCode == "circlepost.rate_limited")
        let retryAfter = try #require(r.headers.first { $0.name == "Retry-After" }.flatMap { Int64($0.value) })
        #expect(retryAfter == 86400 - now % 86400)
        r = await provider.handle(issuance(try wallet.body(try (0..<2).map { _ in try wallet.blind() }, issuedAt: now)))
        #expect(r.status == 200)
        // Evidence, attester, key and time failures are one undetailed 403.
        for bad in [try wallet.body([try wallet.blind()], issuedAt: now, token: Array(repeating: 7, count: 32)),
                    try wallet.body([try wallet.blind()], issuedAt: now, attester: "apple-app-attest"),
                    try wallet.body([try wallet.blind()], issuedAt: now - 301),
                    try wallet.body([try wallet.blind()], issuedAt: now + 61)] {
            r = await provider.handle(issuance(bad))
            #expect(r.status == 403 && r.problemCode == "circlepost.admission_rejected")
        }
        // Malformed: non-canonical JSON, too many messages, wrong media type.
        var spaced = body
        spaced.insert(0x20, at: 1)
        r = await provider.handle(issuance(spaced))
        #expect(r.status == 400 && r.problemCode == "circlepost.invalid_request")
        r = await provider.handle(issuance(try wallet.body(try (0..<5).map { _ in try wallet.blind() }, issuedAt: now)))
        #expect(r.status == 400)
        r = await provider.handle(issuance(body, contentType: "text/plain"))
        #expect(r.status == 415)
        // A comma, or a second field line, is a repeated field (CP-AP-001 §13).
        r = await provider.handle(issuance(body, contentType: "application/json, application/json"))
        #expect(r.status == 400 && r.problemCode == "circlepost.invalid_request")
        var twice = issuance(body)
        twice.headers.append(ProviderHeader("Content-Type", "application/json"))
        r = await provider.handle(twice)
        #expect(r.status == 400 && r.problemCode == "circlepost.invalid_request")
    }

    @Test func aRevokedEnrollmentTokenIsRejected() async throws {
        let clock = ManualClock()
        let provider = try await makeAdmissionProvider(clock, config: try admissionConfig(revoked: true))
        let wallet = try await discoveredWallet(provider)
        let r = await provider.handle(issuance(try wallet.body([try wallet.blind()], issuedAt: clock.now)))
        #expect(r.status == 403 && r.problemCode == "circlepost.admission_rejected")
    }

    @Test func provisionRedeemsExactlyOneTokenOnce() async throws {
        let clock = ManualClock()
        let provider = try await makeAdmissionProvider(clock, config: try admissionConfig(newCirclesPerHour: 2))
        let now = clock.now
        let tokens = try await obtainTokens(provider, 4, now: now)
        let alice = TestMember(), bob = TestMember()
        let p = try provisionBody(members: [alice, bob], issuedAt: now)
        let formation = "/v1/formations/\(p.formationID)"
        // No token, a malformed one, a tampered one: one code, nothing reserved.
        var tampered = Array(tokens[0].utf8)
        tampered[tampered.count - 3] = tampered[tampered.count - 3] == UInt8(ascii: "A") ? UInt8(ascii: "B") : UInt8(ascii: "A")
        for token in [nil, "AAAA", String(decoding: tampered, as: UTF8.self)] {
            let r = await provider.handle(withToken(try signed(alice, now: now, "PUT", formation, json: p.body), token))
            #expect(r.status == 403 && r.problemCode == "circlepost.admission_required")
        }
        // Two tokens on one request: refused too.
        var two = try signed(alice, now: now, "PUT", formation, json: p.body)
        two = withToken(withToken(two, tokens[0]), tokens[1])
        var r = await provider.handle(two)
        #expect(r.status == 403 && r.problemCode == "circlepost.admission_required")
        r = await provider.handle(withToken(try signed(alice, now: now, "PUT", formation, json: p.body), tokens[0]))
        #expect(r.status == 201)
        // An identical retry evaluates no token.
        r = await provider.handle(try signed(alice, now: now, "PUT", formation, json: p.body))
        #expect(r.status == 200)
        // The spent token does not admit another formation.
        let q = try provisionBody(members: [alice, bob], issuedAt: now)
        r = await provider.handle(withToken(try signed(alice, now: now, "PUT", "/v1/formations/\(q.formationID)", json: q.body), tokens[0]))
        #expect(r.status == 403 && r.problemCode == "circlepost.admission_required")
        r = await provider.handle(withToken(try signed(alice, now: now, "PUT", "/v1/formations/\(q.formationID)", json: q.body), tokens[1]))
        #expect(r.status == 201)
        // The hourly window (2) is full: 503 with Retry-After, and the token stays unspent.
        let s = try provisionBody(members: [alice, bob], issuedAt: now)
        r = await provider.handle(withToken(try signed(alice, now: now, "PUT", "/v1/formations/\(s.formationID)", json: s.body), tokens[2]))
        #expect(r.status == 503 && r.problemCode == "circlepost.delivery_service_unavailable")
        #expect(r.headers.first { $0.name == "Retry-After" }?.value == String(3600 - now % 3600))
        clock.advance(3600 - now % 3600)
        let later = clock.now
        let t = try provisionBody(members: [alice, bob], issuedAt: later)
        r = await provider.handle(withToken(try signed(alice, now: later, "PUT", "/v1/formations/\(t.formationID)", json: t.body), tokens[2]))
        #expect(r.status == 201)
    }

    /// CP-AP-001 §13: the field means something only where CP-CA-001 §5 asks
    /// for it, and only after the proof.
    @Test func theTokenFieldIsIgnoredElsewhereAndReadAfterTheProof() async throws {
        let clock = ManualClock()
        let provider = try await makeAdmissionProvider(clock, config: try admissionConfig())
        let now = clock.now
        let token = try await obtainTokens(provider, 1, now: now)[0]
        let alice = TestMember(), bob = TestMember(), outsider = TestMember()
        let p = try provisionBody(members: [alice, bob], issuedAt: now)
        let formation = "/v1/formations/\(p.formationID)"
        // A malformed token, a comma or a repetition never hides a missing or wrong proof.
        for bad in [["AAAA"], ["a, b"], ["AAAA", "AAAA"]] {
            func add(_ r: ProviderRequest) -> ProviderRequest { bad.reduce(r) { withToken($0, $1) } }
            var unsigned = try signed(alice, now: now, "PUT", formation, json: p.body)
            unsigned.headers.removeAll { ["CirclePost-Member-ID", "Signature-Input", "Signature"].contains($0.name) }
            var r = await provider.handle(add(unsigned))
            #expect(r.status == 401 && r.problemCode == "circlepost.authentication_required")
            r = await provider.handle(add(try signed(alice, key: outsider.key, now: now, "PUT", formation, json: p.body)))
            #expect(r.status == 401 && r.problemCode == "circlepost.authentication_failed")
            r = await provider.handle(add(try signed(alice, now: now, "PUT", formation, json: p.body)))
            #expect(r.status == 403 && r.problemCode == "circlepost.admission_required")
        }
        var r = await provider.handle(withToken(try signed(alice, now: now, "PUT", formation, json: p.body), token))
        #expect(r.status == 201)
        let circle = "/v1/circles/\(try #require(try object(r)["circleID"]?.stringValue))"
        // Everything else ignores it: retry, activation (not in `required`), reads, Append, discovery, issuance.
        func junk(_ r: ProviderRequest) -> ProviderRequest { withToken(withToken(r, "a, b"), "") }
        #expect(await provider.handle(junk(try signed(alice, now: now, "PUT", formation, json: p.body))).status == 200)
        let confirmation = Array("{\"formationID\":\"\(p.formationID)\",\"rosterCommitment\":\"\(p.commitment)\"}".utf8)
        for (m, status) in [(alice, 202), (bob, 200)] {
            #expect(await provider.handle(junk(try signed(m, now: now, "POST", formation + "/activation", json: confirmation))).status == status)
        }
        #expect(await provider.handle(junk(try signed(bob, now: now, "GET", circle + "/head"))).status == 200)
        r = await provider.handle(junk(try signed(bob, now: now, "POST", circle + "/messages?atHead=0", octets: [1],
                                                  messageID: "m1.\(now).\(randomID())")))
        #expect(r.status == 201)
        let discovery = ProviderRequest(method: "GET", target: "/v1/capabilities",
                                        headers: [ProviderHeader("Host", "provider.example:8443")], body: nil)
        #expect(await provider.handle(junk(discovery)).status == 200)
        let wallet = try await discoveredWallet(provider)
        #expect(await provider.handle(junk(issuance(try wallet.body([try wallet.blind()], issuedAt: now)))).status == 200)
        await provider.close()
    }

    @Test func activationRedemptionWhenRequired() async throws {
        let clock = ManualClock()
        let provider = try await makeAdmissionProvider(clock, config: try admissionConfig(required: ["provision", "activation"]))
        let now = clock.now
        let tokens = try await obtainTokens(provider, 3, now: now)
        let alice = TestMember(), bob = TestMember()
        let p = try provisionBody(members: [alice, bob], issuedAt: now)
        let formation = "/v1/formations/\(p.formationID)"
        var r = await provider.handle(withToken(try signed(alice, now: now, "PUT", formation, json: p.body), tokens[0]))
        #expect(r.status == 201)
        let confirmation = Array("{\"formationID\":\"\(p.formationID)\",\"rosterCommitment\":\"\(p.commitment)\"}".utf8)
        r = await provider.handle(try signed(alice, now: now, "POST", formation + "/activation", json: confirmation))
        #expect(r.status == 403 && r.problemCode == "circlepost.admission_required")
        r = await provider.handle(withToken(try signed(alice, now: now, "POST", formation + "/activation", json: confirmation), tokens[1]))
        #expect(r.status == 202)
        // A retry of the recorded activation evaluates no token.
        r = await provider.handle(try signed(alice, now: now, "POST", formation + "/activation", json: confirmation))
        #expect(r.status == 202)
        r = await provider.handle(withToken(try signed(bob, now: now, "POST", formation + "/activation", json: confirmation), tokens[2]))
        #expect(r.status == 200)
        #expect(try object(r)["state"]?.stringValue == "active")
    }
}
