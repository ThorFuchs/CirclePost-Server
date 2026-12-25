#!/usr/bin/env bash
# Uses this repository as an app does that adds it by URL and version: a fresh
# package outside the checkout starts the server, asks it once and stops it.
# It checks the committed state (HEAD) under a version that exists only in a
# temporary clone.
#
#   scripts/package-consumer-check.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
version="0.0.1"

git -c advice.detachedHead=false clone -q --no-tags "file://$root" "$work/CirclePost-Server"
git -C "$work/CirclePost-Server" tag --no-sign "$version"

mkdir -p "$work/app/Sources/app"
cat > "$work/app/Package.swift" <<EOF
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "app",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "file://$work/CirclePost-Server", exact: "$version")],
    targets: [.executableTarget(name: "app", dependencies: [.product(name: "CircleMonitorKit", package: "CirclePost-Server")])]
)
EOF
cat > "$work/app/Sources/app/main.swift" <<'EOF'
import CircleMonitorKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

var settings = MonitorSettings()
settings.port = 0
let model = MonitorModel(settings: settings, language: .english)
await model.start()
guard let session = model.phase.session else { fatalError("\(model.phase)") }
let (_, response) = try await URLSession.shared.data(from: URL(string: session.listen + "/v1/capabilities")!)
guard (response as? HTTPURLResponse)?.statusCode == 200 else { fatalError("\(response)") }
await model.stop()
guard model.phase == .stopped else { fatalError("\(model.phase)") }
print("started, answered and stopped")
EOF
swift run --package-path "$work/app" app
