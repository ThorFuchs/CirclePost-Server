import AsyncHTTPClient
import Crypto
import Foundation
import NIOCore
import NIOSSL
import ServiceLifecycle
import Testing
import X509
@testable import CircleProvider
@testable import CircleProviderServer

/// A throwaway CA with one leaf for `localhost`, made anew for every test.
struct TestCA {
    let root: Certificate
    let leaf: Certificate
    let leafKey = P256.Signing.PrivateKey()

    init() throws {
        let caKey = P256.Signing.PrivateKey()
        let caName = try DistinguishedName { CommonName("CirclePost test CA \(UUID().uuidString)") }
        let from = Date().addingTimeInterval(-60), to = Date().addingTimeInterval(3600)
        root = try Certificate(
            version: .v3, serialNumber: .init(), publicKey: .init(caKey.publicKey), notValidBefore: from, notValidAfter: to,
            issuer: caName, subject: caName, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
                Critical(KeyUsage(keyCertSign: true))
            }, issuerPrivateKey: .init(caKey))
        leaf = try Certificate(
            version: .v3, serialNumber: .init(), publicKey: .init(leafKey.publicKey), notValidBefore: from, notValidAfter: to,
            issuer: caName, subject: try DistinguishedName { CommonName("localhost") }, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                try ExtendedKeyUsage([.serverAuth])
                SubjectAlternativeNames([.dnsName("localhost")])
            }, issuerPrivateKey: .init(caKey))
    }

    func write(_ name: String, _ pem: String) throws -> String {
        let path = NSTemporaryDirectory() + "circle-tls-test-" + UUID().uuidString + "-" + name
        try Data(pem.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    func tls(key: P256.Signing.PrivateKey? = nil) throws -> ServerTLS {
        let certificate = try write("chain.pem", try leaf.serializeAsPEM().pemString)
        let keyFile = try write("key.pem", (key ?? leafKey).pemRepresentation)
        defer { for path in [certificate, keyFile] { try? FileManager.default.removeItem(atPath: path) } }
        return try ServerTLS(certificateChainFile: certificate, privateKeyFile: keyFile)
    }
}

@Suite struct TLSTests {
    /// Runs the TLS listener on a free loopback port for the body.
    func withServer(_ ca: TestCA, _ body: @Sendable (CircleProvider, Int) async throws -> Void) async throws {
        let provider = try await makeProvider(ProviderClock())
        let (ports, bound) = AsyncStream.makeStream(of: Int.self)
        let application = ProviderServer.application(provider: provider, tls: try ca.tls(), onRunning: { bound.yield($0) })
        let group = ServiceGroup(configuration: .init(services: [.init(service: application)], logger: ProviderServer.quietLogger))
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            tasks.addTask {
                defer { bound.finish() }
                try await group.run()
            }
            var iterator = ports.makeAsyncIterator()
            let port = try #require(await iterator.next())
            do { try await body(provider, port) } catch {
                await group.triggerGracefulShutdown()
                throw error
            }
            await group.triggerGracefulShutdown()
            try await tasks.waitForAll()
        }
        await provider.close()
    }

    func withClient<T: Sendable>(trusting root: Certificate?, maximum: TLSVersion? = nil,
                                 _ body: (HTTPClient) async throws -> T) async throws -> T {
        var tls = TLSConfiguration.makeClientConfiguration()
        if let root { tls.trustRoots = .certificates([try NIOSSLCertificate(bytes: Array(root.serializeAsPEM().pemString.utf8), format: .pem)]) }
        if let maximum {
            tls.minimumTLSVersion = .tlsv1
            tls.maximumTLSVersion = maximum
        }
        var configuration = HTTPClient.Configuration(tlsConfiguration: tls)
        configuration.httpVersion = .http1Only
        // One attempt: a refused handshake is the result, not a reason to retry.
        configuration.connectionPool.retryConnectionEstablishment = false
        // On Apple platforms Network.framework otherwise holds a refused
        // handshake until the connect timeout.
        configuration.networkFrameworkWaitForConnectivity = false
        return try await HTTPClient.withHTTPClient(configuration: configuration, body)
    }

    func send(_ request: ProviderRequest, port: Int, _ client: HTTPClient) async throws -> (status: Int, body: [UInt8]) {
        var http = HTTPClientRequest(url: "https://localhost:\(port)\(request.target)")
        http.method = .init(rawValue: request.method)
        for header in request.headers where header.name != "Content-Length" { http.headers.add(name: header.name, value: header.value) }
        if let body = request.body { http.body = .bytes(body) }
        let response = try await client.execute(http, timeout: .seconds(10))
        return (Int(response.status.code), Array(buffer: try await response.body.collect(upTo: 1 << 20)))
    }

    @Test func aTrustingClientReachesTheOriginItself() async throws {
        let ca = try TestCA()
        try await withServer(ca) { provider, port in
            try await withClient(trusting: ca.root) { client in
                let alice = TestMember(), bob = TestMember()
                let now = provider.now
                let p = try provisionBody(members: [alice, bob], issuedAt: now)
                let r = try await send(try signed(alice, now: now, "PUT", "/v1/formations/\(p.formationID)", json: p.body), port: port, client)
                #expect(r.status == 201)
                // The listener is the origin: its own address is no alias.
                let q = try provisionBody(members: [alice, bob], issuedAt: now)
                var foreign = try signed(alice, now: now, "PUT", "/v1/formations/\(q.formationID)", json: q.body)
                foreign.headers = foreign.headers.map { $0.name == "Host" ? ProviderHeader("Host", "localhost:\(port)") : $0 }
                #expect(try await send(foreign, port: port, client).status == 400)
            }
        }
    }

    @Test func anUntrustedCAAndOldTLSAreRefused() async throws {
        let ca = try TestCA(), other = try TestCA()
        try await withServer(ca) { _, port in
            let capabilities = ProviderRequest(method: "GET", target: "/v1/capabilities",
                                               headers: [ProviderHeader("Host", "provider.example:8443")], body: nil)
            await #expect(throws: (any Error).self) {
                try await withClient(trusting: other.root) { _ = try await send(capabilities, port: port, $0) }
            }
            await #expect(throws: (any Error).self) {
                try await withClient(trusting: ca.root, maximum: .tlsv11) { _ = try await send(capabilities, port: port, $0) }
            }
            // Counter-check: the same client settings work with TLS 1.2.
            let r = try await withClient(trusting: ca.root, maximum: .tlsv12) { try await send(capabilities, port: port, $0) }
            #expect(r.status == 200)
        }
    }

    @Test func aBadConfigurationFailsBeforeTheListenerStarts() throws {
        let ca = try TestCA()
        #expect(throws: ServerTLS.Invalid.self) { try ca.tls(key: P256.Signing.PrivateKey()) }
        #expect(throws: ServerTLS.Invalid.self) { try ServerTLS(certificateChainFile: "/nonexistent.pem", privateKeyFile: "/nonexistent.pem") }
    }
}
