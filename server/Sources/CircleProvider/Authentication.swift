import Crypto
import Foundation

/// A request whose header and body syntax passed (RFC 9421 signature,
/// RFC 9530 digest, CirclePost proof profile); the signature is not verified yet.
struct SignedRequest: Sendable {
    var route: Route
    var memberID: String
    var keyID: String
    var nonce: String
    var createdAt: Int64
    var expiresAt: Int64
    var messageID: String?
    var body: [UInt8]
    var signature: [UInt8]
    var signatureBase: [UInt8]

    /// `validFirstProofTime` of the Node provider: created at most 60 s
    /// ahead and 300 s back, expiring after now, within 300 s of both.
    func validTime(_ now: Int64) -> Bool {
        now >= 0 && now <= Syntax.maxTime && createdAt >= 0 && expiresAt <= Syntax.maxTime &&
            createdAt <= now + 60 && createdAt >= now - 300 && expiresAt > now && expiresAt > createdAt &&
            expiresAt - createdAt <= 300 && expiresAt - now <= 300
    }

    func verify(publicKey: [UInt8]) -> Bool {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) else { return false }
        return key.isValidSignature(signature, for: signatureBase)
    }
}

/// Request proof syntax, after `inspectScopedRaw`, `proofSyntax`,
/// `signatureParameters`, `collectBody` and `signatureBase` of the Node
/// provider (src/http-auth.mjs).
enum Authentication {
    private static let forbidden: Set<String> = ["authorization", "cookie", "range", "content-encoding", "trailer"]

    /// CP-AP-001 §13 for discovery, the bodyless operation without a proof.
    static func inspectDiscovery(_ request: ProviderRequest, offer: ServiceOffer) throws(Denial) {
        let map = try headers(request.headers, authority: offer.authority)
        let content = try Content(map, mediaType: nil, limit: 0)
        if map["circlepost-message-id"] != nil { throw .invalid }
        _ = try content.collect(request.body)
    }

    /// The message rules of CP-AP-001 §13 that hold for every operation: no
    /// forbidden field, unambiguous framing, the exact media type and the
    /// size limit.
    struct Content {
        private var limit: Int
        private var length: Int?

        /// - Parameters:
        ///   - mediaType: The one the operation asks for; nil if it has no content.
        ///   - limit: The most content octets the operation takes.
        init(_ map: [String: [String]], mediaType: String?, limit: Int) throws(Denial) {
            self.limit = limit
            for name in map.keys where forbidden.contains(name) || name.hasPrefix("if-") { throw .invalid }
            for name in ["content-length", "transfer-encoding"] where (map[name]?.count ?? 0) > 1 { throw .invalid }
            if repeats(map, "content-type") { throw .invalid }
            if map["content-length"] != nil && map["transfer-encoding"] != nil { throw .invalid }
            if let value = map["content-length"]?.first {
                guard Syntax.isDecimal(Substring(value)) else { throw .invalid }
                guard value.utf8.count <= 5, let n = Int(value), n <= limit else {
                    throw mediaType != nil ? Denial(413, "payload_too_large") : .invalid
                }
                length = n
            }
            if let mediaType {
                guard map["content-type"]?.first == mediaType else { throw Denial(415, "unsupported_media_type") }
                if length == 0 { throw .invalid }
            } else if map["content-type"] != nil || map["content-digest"] != nil || map["transfer-encoding"] != nil {
                throw .invalid
            }
        }

        /// The received content, once it agrees with the framing.
        func collect(_ body: [UInt8]?) throws(Denial) -> [UInt8] {
            let body = body ?? []
            if body.count > limit { throw limit > 0 ? Denial(413, "payload_too_large") : .invalid }
            if let length, length != body.count { throw .invalid }
            if limit > 0 && body.isEmpty { throw .invalid }
            return body
        }
    }

    /// CP-AP-001 §13: a comma in a security field counts as a repeated field.
    /// A repeated Content-Type is a generic 400; a repeated proof field,
    /// Content-Digest or CirclePost-Message-ID is an invalid proof (401).
    static func repeats(_ map: [String: [String]], _ name: String) -> Bool {
        guard let values = map[name] else { return false }
        return values.count > 1 || values.contains { $0.contains(",") }
    }

    static func inspect(_ request: ProviderRequest, route: Route, offer: ServiceOffer) throws(Denial) -> SignedRequest {
        let map = try headers(request.headers, authority: offer.authority)
        // proofSyntax
        let bodyRequired = route.kind.hasContent
        let mediaType = route.kind == .append ? "application/octet-stream" : "application/json"
        let content = try Content(map, mediaType: bodyRequired ? mediaType : nil,
                                  limit: bodyRequired ? (route.kind == .append ? 65536 : 16384) : 0)
        if route.kind != .append && map["circlepost-message-id"] != nil { throw .invalid }
        var messageID: String?
        let repeatsMessageID = repeats(map, "circlepost-message-id")
        if route.kind == .append && !repeatsMessageID {
            guard let id = one(map, "circlepost-message-id"), Syntax.messageIDIssued(id) != nil else { throw .invalid }
            messageID = id
        }
        if map["circlepost-member-id"] == nil && map["signature-input"] == nil && map["signature"] == nil {
            throw Denial(401, "authentication_required")
        }
        if repeatsMessageID { throw .failed }
        guard let memberID = one(map, "circlepost-member-id"), Syntax.isID(memberID),
              route.memberID == nil || route.memberID == memberID,
              let input = one(map, "signature-input"),
              let parameters = SignatureParameters(input, route: route),
              route.kind != .rotationConfirm || route.keyID == parameters.keyID,
              let field = one(map, "signature")
        else { throw .failed }
        // Signature: label=:base64:
        guard let equals = field.firstIndex(of: "="), field[..<equals] == parameters.label,
              let signature = Base64.byteSequence(field[field.index(after: equals)...], count: 64)
        else { throw .failed }
        var digest: [UInt8]?
        var contentType: String?
        if bodyRequired {
            guard let digestField = one(map, "content-digest"), digestField.hasPrefix("sha-256="),
                  let d = Base64.byteSequence(digestField.dropFirst("sha-256=".count), count: 32),
                  let type = one(map, "content-type")
            else { throw .failed }
            digest = d
            contentType = type
        }
        // collectBody
        let body = try content.collect(request.body)
        if let digest, [UInt8](SHA256.hash(data: body)) != digest { throw .failed }
        // signatureBase
        var lines = [
            "\"@method\": " + route.method,
            "\"@target-uri\": " + offer.origin + route.target,
            "\"circlepost-member-id\": " + memberID,
        ]
        if let digest, let contentType {
            lines.append("\"content-digest\";sf: sha-256=:" + Base64.standard(digest) + ":")
            lines.append("\"content-type\": " + contentType)
        }
        if let messageID { lines.append("\"circlepost-message-id\": " + messageID) }
        lines.append("\"@signature-params\": " + parameters.canonical)
        return SignedRequest(
            route: route, memberID: memberID, keyID: parameters.keyID, nonce: parameters.nonce,
            createdAt: parameters.createdAt, expiresAt: parameters.expiresAt, messageID: messageID,
            body: body, signature: signature, signatureBase: Array(lines.joined(separator: "\n").utf8))
    }

    /// `collectHeaders`: token names, field-value octets, 16384 bytes in all,
    /// exactly one Host equal to the pinned authority; names lowercased,
    /// values trimmed of optional whitespace.
    static func headers(_ occurrences: [ProviderHeader], authority: String) throws(Denial) -> [String: [String]] {
        var map: [String: [String]] = [:]
        var total = 0
        for header in occurrences {
            guard Syntax.isToken(header.name),
                  header.value.utf8.allSatisfy({ $0 == 0x09 || ($0 >= 0x20 && $0 != 0x7F) }) else { throw .invalid }
            total += header.name.utf8.count + header.value.utf8.count
            if total > 16384 { throw Denial(431, "invalid_request") }
            let trimmed = header.value.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            map[header.name.lowercased(), default: []].append(trimmed)
        }
        guard let hosts = map["host"], hosts.count == 1, hosts[0] == authority else { throw .invalid }
        return map
    }

    private static func one(_ map: [String: [String]], _ name: String) -> String? {
        guard let values = map[name], values.count == 1 else { return nil }
        return values[0]
    }
}

/// The restricted Signature-Input profile: one label, the exact ordered
/// component list of the operation, then created, expires, keyid, nonce and
/// tag="circlepost-v1"; `canonical` is the RFC 9421 `@signature-params` value.
struct SignatureParameters {
    var label: Substring
    var createdAt: Int64
    var expiresAt: Int64
    var keyID: String
    var nonce: String
    var canonical: String

    init?(_ value: String, route: Route) {
        var s = Substring(value)
        // label=(
        guard let first = s.utf8.first, first == UInt8(ascii: "*") || (first >= 0x61 && first <= 0x7A) else { return nil }
        let labelEnd = s.utf8.firstIndex { b in
            !((b >= 0x61 && b <= 0x7A) || Syntax.isDigit(b) || "_.*-".utf8.contains(b))
        } ?? s.endIndex
        label = s[..<labelEnd]
        s = s[labelEnd...]
        guard s.hasPrefix("=(") else { return nil }
        s = s.dropFirst(2)
        var components = ["\"@method\"", "\"@target-uri\"", "\"circlepost-member-id\""]
        if route.kind.hasContent { components += ["\"content-digest\";sf", "\"content-type\""] }
        if route.kind == .append { components.append("\"circlepost-message-id\"") }
        SignatureParameters.skipSpaces(&s)
        for (i, component) in components.enumerated() {
            if component == "\"content-digest\";sf" {
                guard s.hasPrefix("\"content-digest\";") else { return nil }
                s = s.dropFirst("\"content-digest\";".count)
                SignatureParameters.skipSpaces(&s)
                guard s.hasPrefix("sf") else { return nil }
                s = s.dropFirst(2)
                if s.hasPrefix("=?1") { s = s.dropFirst(3) }
            } else {
                guard s.hasPrefix(component) else { return nil }
                s = s.dropFirst(component.count)
            }
            if i < components.count - 1 {
                guard s.hasPrefix(" ") else { return nil }
                SignatureParameters.skipSpaces(&s)
            }
        }
        SignatureParameters.skipSpaces(&s)
        guard s.hasPrefix(")") else { return nil }
        s = s.dropFirst()
        // `; *name=value`: spaces only after each semicolon.
        func parameter(_ name: String, _ s: inout Substring) -> Substring? {
            guard s.hasPrefix(";") else { return nil }
            s = s.dropFirst()
            SignatureParameters.skipSpaces(&s)
            guard s.hasPrefix(name + "=") else { return nil }
            s = s.dropFirst(name.count + 1)
            let end = s.firstIndex(of: ";") ?? s.endIndex
            defer { s = s[end...] }
            return s[..<end]
        }
        func timestamp(_ text: Substring?) -> Int64? {
            guard var text else { return nil }
            var negative = false
            if text.hasPrefix("-") { negative = true; text = text.dropFirst() }
            guard (1...15).contains(text.utf8.count), text.utf8.allSatisfy(Syntax.isDigit), let n = Int64(text) else { return nil }
            if negative && n != 0 { return nil }
            return n <= Syntax.maxTime ? n : nil
        }
        func quotedID(_ text: Substring?) -> String? {
            guard let text, text.utf8.count == 24, text.hasPrefix("\""), text.hasSuffix("\"") else { return nil }
            let id = String(text.dropFirst().dropLast())
            return Syntax.isID(id) ? id : nil
        }
        guard let created = timestamp(parameter("created", &s)),
              let expires = timestamp(parameter("expires", &s)),
              let keyID = quotedID(parameter("keyid", &s)),
              let nonce = quotedID(parameter("nonce", &s)),
              parameter("tag", &s) == "\"circlepost-v1\"", s.isEmpty
        else { return nil }
        createdAt = created
        expiresAt = expires
        self.keyID = keyID
        self.nonce = nonce
        canonical = "(" + components.joined(separator: " ") + ");created=\(created);expires=\(expires);keyid=\""
            + keyID + "\";nonce=\"" + nonce + "\";tag=\"circlepost-v1\""
    }

    private static func skipSpaces(_ s: inout Substring) {
        while s.hasPrefix(" ") { s = s.dropFirst() }
    }
}
