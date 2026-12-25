// swift-tools-version: 6.4
// The Delivery Service and the kit of Circle Monitor for an app that adds this
// repository by URL: SwiftPM reads only a manifest in the root. The sources
// are those of server/ and monitor/. The tests, the command `circle-provider`
// and the app Circle Monitor stay in the packages there, so an app gets none of
// what only they need. scripts/package-consumer-check.sh uses this manifest as
// an app would. A dependency changed in server/ or monitor/ changes here too.
// Local development only: no conformance claim, nothing is deployed.
import PackageDescription

let package = Package(
    name: "CirclePost-Server",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "CircleProvider", targets: ["CircleProvider"]),
        .library(name: "CircleProviderServer", targets: ["CircleProviderServer"]),
        .library(name: "CircleMonitorKit", targets: ["CircleMonitorKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.30.0"),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0" ..< "6.0.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-SQLite.git", from: "1.7.0"),
        .package(url: "https://github.com/ThorFuchs/Swift-JSON.git", from: "2.0.1"),
    ],
    targets: [
        .target(
            name: "CircleProvider",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
                .product(name: "SQLiteSwift", package: "Swift-SQLite"),
                .product(name: "JSON", package: "Swift-JSON"),
            ],
            path: "server/Sources/CircleProvider"
        ),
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
            ],
            path: "server/Sources/CircleProviderServer"
        ),
        .target(
            name: "CircleMonitorKit",
            dependencies: [
                "CircleProvider", "CircleProviderServer",
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
                .product(name: "Logging", package: "swift-log"),
            ],
            path: "monitor/Sources/CircleMonitorKit"
        ),
    ]
)
