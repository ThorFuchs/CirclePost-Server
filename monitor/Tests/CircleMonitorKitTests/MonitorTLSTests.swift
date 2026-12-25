import AsyncHTTPClient
import Crypto
import Foundation
import NIOSSL
import Testing
import X509
@testable import CircleMonitorKit

/// A throwaway self-signed certificate for `localhost`, written as the two
/// PEM files the settings name.
struct TestIdentity {
    let certificate: Certificate
    let directory: String
    var certificatePath: String { directory + "/server.pem" }
    var keyPath: String { directory + "/server-key.pem" }

    init() throws {
        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName { CommonName("localhost") }
        certificate = try Certificate(
            version: .v3, serialNumber: .init(), publicKey: .init(key.publicKey),
            notValidBefore: Date().addingTimeInterval(-60), notValidAfter: Date().addingTimeInterval(3600),
            issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                // Apple's trust evaluation asks for serverAuth.
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames([.dnsName("localhost")])
            },
            issuerPrivateKey: .init(key))
        directory = NSTemporaryDirectory() + "circle-monitor-tls-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try Data(try certificate.serializeAsPEM().pemString.utf8).write(to: URL(fileURLWithPath: certificatePath))
        try Data(key.pemRepresentation.utf8).write(to: URL(fileURLWithPath: keyPath))
    }

    func remove() { try? FileManager.default.removeItem(atPath: directory) }
}

@Suite(.serialized) struct MonitorTLSTests {
    @MainActor @Test func servesHTTPSAsTheOrigin() async throws {
        let identity = try TestIdentity()
        defer { identity.remove() }
        var settings = MonitorSettings()
        settings.port = 0
        settings.origin = "https://localhost:8443"
        settings.tlsCertificate = identity.certificatePath
        settings.tlsKey = identity.keyPath
        let model = MonitorModel(settings: settings)
        await model.start()
        let session = try #require(model.phase.session, "\(model.phase)")
        #expect(session.listen.hasPrefix("https://127.0.0.1:"))

        let port = try #require(URL(string: session.listen)?.port)
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.trustRoots = .certificates([try NIOSSLCertificate(
            bytes: Array(identity.certificate.serializeAsPEM().pemString.utf8), format: .pem)])
        var configuration = HTTPClient.Configuration(tlsConfiguration: tls)
        configuration.networkFrameworkWaitForConnectivity = false
        let status = try await HTTPClient.withHTTPClient(configuration: configuration) { client in
            var request = HTTPClientRequest(url: "https://localhost:\(port)/v1/capabilities")
            // The listener is the origin and rewrites no Host.
            request.headers.add(name: "Host", value: "localhost:8443")
            return try await client.execute(request, timeout: .seconds(10)).status.code
        }
        #expect(status == 200)
        await model.stop()
    }

    @MainActor @Test func halfOrUnreadableTLSFailsTheStart() async throws {
        var settings = MonitorSettings()
        settings.port = 0
        settings.tlsCertificate = "/nonexistent.pem"
        let half = MonitorModel(settings: settings)
        await half.start()
        #expect(half.phase == .failed("TLS braucht beide Dateien: Zertifikat und privaten Schlüssel."))
        let english = MonitorModel(settings: settings, language: .english)
        await english.start()
        #expect(english.phase == .failed("TLS needs both files: the certificate and the private key."))
        settings.tlsKey = "/nonexistent-key.pem"
        let missing = MonitorModel(settings: settings)
        await missing.start()
        guard case .failed(let reason) = missing.phase else {
            Issue.record("expected a failed start, got \(missing.phase)")
            return
        }
        #expect(reason.contains("/nonexistent.pem"))
    }

    @Test func settingsSavedBeforeTLSStillLoad() throws {
        let saved = #"{"host":"127.0.0.1","port":9000,"controlEnabled":false,"controlPort":8788,"origin":"https://a.example"}"#
        let settings = try JSONDecoder().decode(MonitorSettings.self, from: Data(saved.utf8))
        #expect(settings.port == 9000 && settings.tlsCertificate == nil && settings.tlsKey == nil)
    }
}
