import Crypto
import _CryptoExtras
import Foundation
import JSON
import SQLiteSwift

/// CP-CA-001 client admission (candidate optional profile), Delivery Service
/// side: the advertised `clientAdmission` capability, the issuance endpoint
/// `POST /v1/admission/tokens` with the `enrollment-token` attester, and token
/// redemption on first provision (and activation, if required).
///
/// Token type 2 (RFC 9578 §6): Blind RSA 2048, RSABSSA-SHA384-PSS-Deterministic
/// (RFC 9474), with swift-crypto's `_RSA.BlindSigning` (BoringSSL).
///
/// Local development only. The App Attest and Android attesters are not
/// implemented here; a configuration that names them is refused.
public struct AdmissionConfiguration: Sendable {
    public static let profile = "circlepost-client-admission-v1"
    static let issuanceLabel = "CirclePost/admission/1/issuance"
    static let tokenLength = 354
    static let parameters = _RSA.BlindSigning.Parameters<SHA384>.RSABSSA_SHA384_PSS_Deterministic

    struct IssuerKey: Sendable {
        var privateKey: _RSA.BlindSigning.PrivateKey<SHA384>
        var publicKey: _RSA.BlindSigning.PublicKey<SHA384>
        /// The RFC 9578 §6.5 DER SubjectPublicKeyInfo with the RSASSA-PSS OID.
        var spki: [UInt8]
        var tokenKeyID: [UInt8]
        var notAfter: Int64
    }

    struct EnrollmentToken: Sendable {
        var expiresAt: Int64?
        var revoked: Bool
    }

    public var required: [String]
    public var attesters: [String]
    var keys: [IssuerKey]
    public var maxTokensPerRequest: Int64
    public var tokensPerCredentialPerDay: Int64
    public var requestsPerMinute: Int64
    public var newCirclesPerHour: Int64
    /// SHA-256 of each enrollment token: the tokens themselves are never stored.
    var enrollmentTokens: [[UInt8]: EnrollmentToken]

    public struct Invalid: Error, CustomStringConvertible {
        public var description: String
    }

    /// The advertised token key IDs, base64url, ordered by `notAfter`.
    public var tokenKeyIDs: [String] { keys.map { Base64.url($0.tokenKeyID) } }

    /// Reads the JSON configuration shared with the Node harness:
    ///
    ///     {"required":["provision"], "attesters":["enrollment-token"],
    ///      "issuerKeys":[{"privateKey":"issuer.pem","notAfter":1893456000}],
    ///      "issuance":{"maxTokensPerRequest":8,"tokensPerCredentialPerDay":20,"requestsPerMinute":600},
    ///      "newCirclesPerHour":1000,
    ///      "enrollmentTokens":[{"sha256":"<b64url>","expiresAt":1893456000,"revoked":false}]}
    ///
    /// `privateKey` is a PKCS#8 PEM path, relative to the configuration file.
    public init(file path: String) throws {
        let base = (path as NSString).deletingLastPathComponent
        let json = try JSON.parse([UInt8](try Data(contentsOf: URL(fileURLWithPath: path))))
        func fail(_ reason: String) -> Invalid { Invalid(description: "admission configuration: \(reason)") }
        guard case .object(let root) = json else { throw fail("not an object") }
        func strings(_ name: String) throws -> [String] {
            guard case .array(let items)? = root[name] else { throw fail("\(name) must be an array") }
            return try items.map { guard let s = $0.stringValue else { throw fail("\(name) must hold strings") }; return s }
        }
        func positive(_ object: JSONObject, _ name: String) throws -> Int64 {
            guard let n = object[name]?.safeInteger, n > 0 else { throw fail("\(name) must be a positive safe integer") }
            return n
        }
        required = try strings("required")
        guard required == ["provision"] || required == ["provision", "activation"] else {
            throw fail("required must be [\"provision\"] or [\"provision\",\"activation\"]")
        }
        attesters = try strings("attesters")
        guard attesters == ["enrollment-token"] else {
            throw fail("this development server implements only the enrollment-token attester")
        }
        guard case .array(let keyItems)? = root["issuerKeys"], (1...2).contains(keyItems.count) else {
            throw fail("issuerKeys must hold one or two keys")
        }
        keys = try keyItems.map { item in
            guard let k = item.exactObject(["privateKey", "notAfter"]), let file = k["privateKey"]?.stringValue,
                  let notAfter = k["notAfter"]?.safeInteger else { throw fail("issuer key needs privateKey and notAfter") }
            let pemPath = file.hasPrefix("/") ? file : (base as NSString).appendingPathComponent(file)
            let pem = try String(contentsOfFile: pemPath, encoding: .utf8)
            let privateKey = try _RSA.BlindSigning.PrivateKey<SHA384>(pemRepresentation: pem, parameters: Self.parameters)
            guard privateKey.keySizeInBits == 2048 else { throw fail("issuer keys must be RSA 2048") }
            let publicKey = privateKey.publicKey
            let spki = try Self.pssSPKI(pkcs1: [UInt8](publicKey.pkcs1DERRepresentation))
            return IssuerKey(privateKey: privateKey, publicKey: publicKey, spki: spki,
                             tokenKeyID: [UInt8](SHA256.hash(data: spki)), notAfter: notAfter)
        }
        guard keys.map(\.notAfter) == keys.map(\.notAfter).sorted() else { throw fail("issuerKeys must be ordered by notAfter") }
        guard let issuance = root["issuance"]?.exactObject(["maxTokensPerRequest", "tokensPerCredentialPerDay", "requestsPerMinute"])
        else { throw fail("issuance must hold exactly the three bounds") }
        maxTokensPerRequest = try positive(issuance, "maxTokensPerRequest")
        tokensPerCredentialPerDay = try positive(issuance, "tokensPerCredentialPerDay")
        requestsPerMinute = try positive(issuance, "requestsPerMinute")
        newCirclesPerHour = try positive(root, "newCirclesPerHour")
        guard maxTokensPerRequest <= 64 else { throw fail("maxTokensPerRequest above 64") }
        var tokens: [[UInt8]: EnrollmentToken] = [:]
        if case .array(let items)? = root["enrollmentTokens"] {
            for item in items {
                guard case .object(let t) = item, let hash = t["sha256"]?.stringValue.flatMap({ Base64.canonicalURL($0, count: 32) })
                else { throw fail("enrollment token entries need a base64url sha256") }
                tokens[hash] = EnrollmentToken(expiresAt: t["expiresAt"]?.safeInteger, revoked: t["revoked"]?.booleanValue ?? false)
            }
        }
        enrollmentTokens = tokens
    }

    /// RFC 9578 §6.5: SubjectPublicKeyInfo with id-RSASSA-PSS, SHA-384,
    /// MGF1-SHA-384 and salt length 48, around a 2048-bit PKCS#1 key.
    static func pssSPKI(pkcs1: [UInt8]) throws -> [UInt8] {
        let algorithm: [UInt8] = [
            0x30, 0x3d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0a,
            0x30, 0x30, 0xa0, 0x0d, 0x30, 0x0b, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02,
            0xa1, 0x1a, 0x30, 0x18, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x08,
            0x30, 0x0b, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02,
            0xa2, 0x03, 0x02, 0x01, 0x30,
        ]
        guard pkcs1.count == 270 else { throw Invalid(description: "unexpected PKCS#1 key length \(pkcs1.count)") }
        let bitString: [UInt8] = [0x03, 0x82, 0x01, 0x0f, 0x00] + pkcs1
        let content = algorithm + bitString
        return [0x30, 0x82, UInt8(content.count >> 8), UInt8(content.count & 0xff)] + content
    }

    /// The fixed CP-CA-001 §3 TokenChallenge of this origin, and its digest.
    static func challengeDigest(authority: String) -> [UInt8] {
        let name = Array(authority.utf8)
        let length = [UInt8(name.count >> 8), UInt8(name.count & 0xff)]
        let challenge: [UInt8] = [0x00, 0x02] + length + name + [0x00] + length + name
        return [UInt8](SHA256.hash(data: challenge))
    }

    /// The `clientAdmission` discovery object.
    var discovery: WireJSON {
        .object([
            ("profile", .string(Self.profile)),
            ("required", .array(required.map { .string($0) })),
            ("attesters", .array(attesters.map { .string($0) })),
            ("tokenType", .int(2)),
            ("issuerKeys", .array(keys.map { key in
                .object([("tokenKeyID", .string(Base64.url(key.tokenKeyID))), ("publicKey", .string(Base64.url(key.spki))),
                         ("notAfter", .int(key.notAfter))])
            })),
            ("issuance", .object([("maxTokensPerRequest", .int(maxTokensPerRequest)),
                                  ("tokensPerCredentialPerDay", .int(tokensPerCredentialPerDay)),
                                  ("requestsPerMinute", .int(requestsPerMinute))])),
            ("newCirclesPerHour", .int(newCirclesPerHour)),
        ])
    }
}

/// The admission state tables (schema version 4). None of them links an
/// issuance (credential, digest) to a redemption (token nonce, CircleID):
/// CP-CA-001 §6.
enum AdmissionStore {
    static let schema = """
        CREATE TABLE admission_request_digests(
          digest BLOB PRIMARY KEY NOT NULL CHECK(length(digest) = 32),
          expires_at INTEGER NOT NULL
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE admission_issuance_minutes(
          minute INTEGER PRIMARY KEY NOT NULL, requests INTEGER NOT NULL CHECK(requests >= 0)
        ) STRICT;
        CREATE TABLE admission_credentials(
          credential BLOB PRIMARY KEY NOT NULL CHECK(length(credential) = 32),
          day INTEGER NOT NULL, issued INTEGER NOT NULL CHECK(issued >= 0)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE admission_spent_tokens(
          token_key_id BLOB NOT NULL CHECK(length(token_key_id) = 32),
          nonce BLOB NOT NULL CHECK(length(nonce) = 32),
          expires_at INTEGER NOT NULL,
          PRIMARY KEY(token_key_id, nonce)
        ) STRICT, WITHOUT ROWID;
        CREATE TABLE admission_provision_hours(
          hour INTEGER PRIMARY KEY NOT NULL, admitted INTEGER NOT NULL CHECK(admitted >= 0)
        ) STRICT;
        """

    /// Drops every row whose window has ended, by the rules the requests apply.
    static func expire(_ t: SQLiteTransaction, now: Int64) throws(SQLiteError) {
        _ = try t.execute("DELETE FROM admission_request_digests WHERE expires_at < ?", [.integer(now)])
        _ = try t.execute("DELETE FROM admission_issuance_minutes WHERE minute < ?", [.integer(now / 60)])
        _ = try t.execute("DELETE FROM admission_credentials WHERE day < ?", [.integer(now / 86400 - 30)])
        _ = try t.execute("DELETE FROM admission_spent_tokens WHERE expires_at < ?", [.integer(now)])
        _ = try t.execute("DELETE FROM admission_provision_hours WHERE hour < ?", [.integer(now / 3600)])
    }
}

/// A verified, unspent token, to be recorded in the transaction that uses it.
struct AdmissionToken {
    var tokenKeyID: [UInt8]
    var nonce: [UInt8]
    var expiresAt: Int64
}

extension Engine {
    static var admissionRequired: Denial { Denial(403, "admission_required") }
    static var admissionRejected: Denial { Denial(403, "admission_rejected") }

    // MARK: - Issuance (CP-CA-001 §4)

    mutating func issueAdmissionTokens(_ request: ProviderRequest, config: AdmissionConfiguration) throws -> ProviderResponse {
        let map = try Authentication.headers(request.headers, authority: offer.authority)
        for name in map.keys where ["authorization", "cookie", "range", "content-encoding", "trailer", "transfer-encoding",
                                    "circlepost-member-id", "signature-input", "signature", "content-digest",
                                    "circlepost-admission-token"].contains(name) || name.hasPrefix("if-") {
            throw Denial.invalid
        }
        if Authentication.repeats(map, "content-type") { throw Denial.invalid }
        guard map["content-type"] == ["application/json"] else { throw Denial(415, "unsupported_media_type") }
        if let length = map["content-length"] {
            guard length.count == 1, Syntax.isDecimal(Substring(length[0])), let n = Int(length[0]) else { throw Denial.invalid }
            guard n <= 16384 else { throw Denial(413, "payload_too_large") }
        }
        guard let body = request.body, !body.isEmpty else { throw Denial.invalid }
        guard body.count <= 16384 else { throw Denial(413, "payload_too_large") }
        let json: JSON
        do { json = try StrictJSON.parse(body) } catch { throw Denial.invalid }
        guard let object = json.exactObject(["attester", "issuedAt", "tokenKeyID", "blindedMessages", "evidence"]),
              (try? StrictJSON.canonical(json)) == body,
              let attester = object["attester"]?.stringValue, let issuedAt = object["issuedAt"]?.safeInteger,
              let tokenKeyIDText = object["tokenKeyID"]?.stringValue,
              let tokenKeyID = Base64.canonicalURL(tokenKeyIDText, count: 32),
              case .array(let items)? = object["blindedMessages"], !items.isEmpty,
              items.count <= Int(config.maxTokensPerRequest),
              case .object? = object["evidence"]
        else { throw Denial.invalid }
        let blinded = try items.map { item -> [UInt8] in
            guard let text = item.stringValue, let bytes = Base64.canonicalURL(text, count: 256) else { throw Denial.invalid }
            return bytes
        }
        // Cheap checks: issuedAt within the signature window, the replay
        // digest, the namespace-wide bound.
        try observeClock()
        guard issuedAt >= now - 300, issuedAt <= now + 60 else { throw Engine.admissionRejected }
        let core = try StrictJSON.object([("attester", .string(attester)), ("issuedAt", object["issuedAt"]!),
                                          ("tokenKeyID", .string(tokenKeyIDText)), ("blindedMessages", .array(items))])
        var preimage = Array(AdmissionConfiguration.issuanceLabel.utf8) + [0]
        preimage += try StrictJSON.canonical(core)
        let digest = [UInt8](SHA256.hash(data: preimage))
        try tx.exec("DELETE FROM admission_request_digests WHERE expires_at < ?", [.integer(now)])
        if try tx.exists("SELECT 1 FROM admission_request_digests WHERE digest=?", [.blob(digest)]) {
            throw Engine.admissionRejected
        }
        let minute = now / 60
        try tx.exec("DELETE FROM admission_issuance_minutes WHERE minute < ?", [.integer(minute)])
        let requests = try tx.row("SELECT requests FROM admission_issuance_minutes WHERE minute=?", [.integer(minute)])?.int("requests") ?? 0
        guard requests < config.requestsPerMinute else { throw Denial(429, "rate_limited", retryAfter: 60 - now % 60) }
        try tx.exec("""
            INSERT INTO admission_issuance_minutes(minute,requests) VALUES (?,1)
              ON CONFLICT(minute) DO UPDATE SET requests=requests+1
            """, [.integer(minute)])
        // Attester, key and evidence.
        guard config.attesters.contains(attester),
              let key = config.keys.first(where: { $0.tokenKeyID == tokenKeyID }), now <= key.notAfter
        else { throw Engine.admissionRejected }
        let credential: [UInt8]
        switch attester {
        case "enrollment-token":
            guard let evidence = object["evidence"]?.exactObject(["token"]), let text = evidence["token"]?.stringValue,
                  let secret = Base64.canonicalURL(text, count: 32) else { throw Engine.admissionRejected }
            let hash = [UInt8](SHA256.hash(data: secret))
            guard let entry = config.enrollmentTokens[hash], !entry.revoked, entry.expiresAt.map({ now < $0 }) ?? true
            else { throw Engine.admissionRejected }
            credential = hash
        default:
            throw Engine.admissionRejected
        }
        // Per-credential daily bound; a request that would exceed it is rejected whole.
        let day = now / 86400
        try tx.exec("DELETE FROM admission_credentials WHERE day < ?", [.integer(day - 30)])
        let row = try tx.row("SELECT day, issued FROM admission_credentials WHERE credential=?", [.blob(credential)])
        let issuedToday = try row.map { try $0.int("day") == day ? try $0.int("issued") : 0 } ?? 0
        guard issuedToday + Int64(blinded.count) <= config.tokensPerCredentialPerDay else {
            throw Denial(429, "rate_limited", retryAfter: 86400 - now % 86400)
        }
        let signatures: [[UInt8]]
        do {
            signatures = try blinded.map { [UInt8](try key.privateKey.blindSignature(for: $0).rawRepresentation) }
        } catch {
            // A blinded message outside [0, n) is malformed.
            throw Denial.invalid
        }
        try tx.exec("""
            INSERT INTO admission_credentials(credential,day,issued) VALUES (?,?,?)
              ON CONFLICT(credential) DO UPDATE SET day=excluded.day, issued=excluded.issued
            """, [.blob(credential), .integer(day), .integer(issuedToday + Int64(blinded.count))])
        try tx.exec("INSERT INTO admission_request_digests(digest,expires_at) VALUES (?,?)", [.blob(digest), .integer(now + 360)])
        return .json(200, .object([("tokenKeyID", .string(tokenKeyIDText)),
                                   ("blindSignatures", .array(signatures.map { .string(Base64.url($0)) }))]))
    }

    // MARK: - Redemption (CP-CA-001 §5)

    /// Verifies the request's single `CirclePost-Admission-Token`: type 2, an
    /// advertised unexpired key, this origin's challenge, the authenticator,
    /// and not spent. Every failure is the one code `admission_required`.
    func admissionToken(_ request: ProviderRequest, config: AdmissionConfiguration) throws -> AdmissionToken {
        let values = request.headers.filter { $0.name.lowercased() == "circlepost-admission-token" }
        guard values.count == 1,
              let token = Base64.canonicalURL(values[0].value.trimmingCharacters(in: CharacterSet(charactersIn: " \t")),
                                              count: AdmissionConfiguration.tokenLength),
              token[0] == 0, token[1] == 2,
              let key = config.keys.first(where: { $0.tokenKeyID[...] == token[66..<98] }), now <= key.notAfter,
              AdmissionConfiguration.challengeDigest(authority: offer.authority)[...] == token[34..<66]
        else { throw Engine.admissionRequired }
        let signature = _RSA.Signing.RSASignature(rawRepresentation: Data(token[98...]))
        guard key.publicKey.isValidSignature(signature, for: key.publicKey.prepare(Data(token[..<98]))) else {
            throw Engine.admissionRequired
        }
        let nonce = Array(token[2..<34])
        try tx.exec("DELETE FROM admission_spent_tokens WHERE expires_at < ?", [.integer(now)])
        if try tx.exists("SELECT 1 FROM admission_spent_tokens WHERE token_key_id=? AND nonce=?",
                         [.blob(key.tokenKeyID), .blob(nonce)]) {
            throw Engine.admissionRequired
        }
        return AdmissionToken(tokenKeyID: key.tokenKeyID, nonce: nonce, expiresAt: key.notAfter + 300)
    }

    /// The `newCirclesPerHour` window for a first provision: 503 with
    /// Retry-After to the next UTC hour when full.
    func checkProvisionWindow(_ config: AdmissionConfiguration) throws {
        let hour = now / 3600
        let admitted = try tx.row("SELECT admitted FROM admission_provision_hours WHERE hour=?", [.integer(hour)])?.int("admitted") ?? 0
        guard admitted < config.newCirclesPerHour else {
            throw Denial(503, "delivery_service_unavailable", retryAfter: 3600 - now % 3600)
        }
    }

    /// Records the token as spent (and, for a provision, counts the window),
    /// in the transaction that performs the admitted operation.
    func spend(_ token: AdmissionToken, countsProvision: Bool) throws {
        try tx.exec("INSERT INTO admission_spent_tokens(token_key_id,nonce,expires_at) VALUES (?,?,?)",
                    [.blob(token.tokenKeyID), .blob(token.nonce), .integer(token.expiresAt)])
        guard countsProvision else { return }
        let hour = now / 3600
        try tx.exec("DELETE FROM admission_provision_hours WHERE hour < ?", [.integer(hour)])
        try tx.exec("""
            INSERT INTO admission_provision_hours(hour,admitted) VALUES (?,1)
              ON CONFLICT(hour) DO UPDATE SET admitted=admitted+1
            """, [.integer(hour)])
    }
}
