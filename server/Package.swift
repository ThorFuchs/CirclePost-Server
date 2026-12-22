// swift-tools-version: 6.4
// Local CirclePost development provider in Swift: a port of the Node S04 local
// provider harness of CirclePost-Spec (providers/cloudflare/
// local-provider, edition 0.1.0-draft.23) to Hummingbird and Swift-SQLite.
// It serves the CirclePost Core/Pull surface on the loopback interface (later: the
// local network) so the SDKs and demo apps can run against a provider without
// Node. A separate package, so that SDK consumers never inherit its server
// dependencies.
// Local development only: no conformance claim, nothing is deployed.
import PackageDescription

let package = Package(
    name: "CircleProvider",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "CircleProvider", targets: ["CircleProvider"]),
        .library(name: "CircleProviderServer", targets: ["CircleProviderServer"]),
        .executable(name: "circle-provider", targets: ["circle-provider"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.30.0"),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "6.0.0"),
        // Tests only: a throwaway CA and a client that trusts it.
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.10.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.25.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-SQLite.git", from: "1.7.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", from: "2.0.1"),
    ],
    targets: [
        // HTTP-framework-free core: routing, request proof verification,
        // formation, the Core/Pull operations and the SQLite store.
        .target(
            name: "CircleProvider",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                // CP-CA-001 client admission: RFC 9474 blind RSA (BoringSSL).
                .product(name: "_CryptoExtras", package: "swift-crypto"),
                .product(name: "SQLiteSwift", package: "Swift-SQLite"),
                .product(name: "JSON", package: "Swift-JSON"),
            ]
        ),
        // Hummingbird adapter (the stand-in for the TLS edge) and the test
        // control listener.
        .target(
            name: "CircleProviderServer",
            dependencies: [
                "CircleProvider",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdCore", package: "hummingbird"),
                .product(name: "HummingbirdTLS", package: "hummingbird"),
                .product(name: "Logging", package: "swift-log"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
            ]
        ),
        .executableTarget(
            name: "circle-provider",
            dependencies: [
                "CircleProvider", "CircleProviderServer",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
        .testTarget(
            name: "CircleProviderTests",
            dependencies: [
                "CircleProvider", "CircleProviderServer",
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
                .product(name: "JSON", package: "Swift-JSON"),
                .product(name: "SQLiteSwift", package: "Swift-SQLite"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            ],
            // Read through #filePath, so the vectors stay out of the bundle.
            exclude: ["Vectors"]
        ),
    ]
)
