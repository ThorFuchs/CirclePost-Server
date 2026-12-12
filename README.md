# CirclePost-Server

A self-hosted CirclePost Delivery Service in Swift, for local development and the SDK interop runs. It implements the CirclePost Protocol specified in [CirclePost-Spec](https://github.com/ThorFuchs/CirclePost-Spec); it is not part of the specification.

| Directory | Content |
|---|---|
| [`server/`](server/README.md) | Swift package `CircleProvider`: the HTTP-framework-free core (routing, request proof verification, formation, Core/Pull operations, SQLite store), the Hummingbird server and the `circle-provider` executable |
| [`monitor/`](monitor/README.md) | Circle Monitor: a SwiftUI app for macOS that runs the server in-process and shows Circles, members and requests; the `CircleMonitorKit` library is tested on Linux |
| `scripts/build-monitor-app.sh` | builds the monitor as an ad-hoc-signed macOS app bundle |
| `vendor/` | the discovery fixture the tests and the monitor bundle use |

**Local development only.** No conformance, qualification or security claim; nothing is deployed.

## Status

Edition **0.1.0-draft.23** (erratum CP-E01: CirclePost names, labels, error codes and headers). The code moved here from CirclePost-SDK (`provider/` and `monitor/` at SDK commit `ae342fe`) under CP-E01 §6; the SDK repository uses SHA-256 Git objects, so its history could not be carried over. A store of edition 0.1.0-draft.22 that holds Circles is refused, never migrated. `vendor/circlepost-spec/` holds the discovery fixture copied byte-exactly from CirclePost-Spec, with `SHA256SUMS`.

## Test

    swift test --package-path server
    swift test --package-path monitor

The SDK interop runs start `circle-provider` from a checkout of this repository; see CirclePost-SDK `scripts/circle-s04-interop.sh`.
