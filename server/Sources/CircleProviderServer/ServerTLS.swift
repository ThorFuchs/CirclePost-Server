import Foundation
import HummingbirdCore
import HummingbirdTLS
import NIOSSL

/// The listener's own TLS, for a local network: the server then is the
/// CirclePost origin itself instead of standing in for a TLS edge. The
/// operator supplies the certificate chain and the key (for a private CA see
/// scripts/local-ca.sh). TLS 1.2 is the minimum (CP-0001 §3), HTTP/1.1 the
/// only protocol.
public struct ServerTLS: Sendable {
    let builder: HTTPServerBuilder

    /// Reads and checks both PEM files, so that a missing file or a key that
    /// does not belong to the certificate fails before the listener starts.
    /// - Parameters:
    ///   - certificateChainFile: The leaf certificate first, then any intermediates.
    ///   - privateKeyFile: The unencrypted private key of the leaf.
    public init(certificateChainFile: String, privateKeyFile: String) throws {
        try self.init(certificateChain: Self.read(certificateChainFile, "certificate chain", NIOSSLCertificate.fromPEMBytes),
                      privateKey: Self.read(privateKeyFile, "private key") { try NIOSSLPrivateKey(bytes: $0, format: .pem) })
    }

    init(certificateChain: [NIOSSLCertificate], privateKey: NIOSSLPrivateKey) throws {
        guard !certificateChain.isEmpty else { throw Invalid(description: "TLS: the certificate chain is empty") }
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: certificateChain.map { .certificate($0) }, privateKey: .privateKey(privateKey))
        configuration.minimumTLSVersion = .tlsv12
        configuration.applicationProtocols = ["http/1.1"]
        // The context is what checks that key and certificate belong together.
        do { _ = try NIOSSLContext(configuration: configuration) } catch {
            throw Invalid(description: "TLS: the private key does not fit the first certificate (\(error))")
        }
        builder = try .tls(.http1(), tlsConfiguration: configuration)
    }

    private static func read<T>(_ path: String, _ what: String, _ parse: ([UInt8]) throws -> T) throws -> T {
        do { return try parse([UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))) }
        catch { throw Invalid(description: "TLS: cannot read the \(what) \(path) (PEM expected)") }
    }

    public struct Invalid: Error, CustomStringConvertible, Sendable {
        public var description: String

        public init(description: String) { self.description = description }
    }
}
