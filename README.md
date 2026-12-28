<!-- circlepost-banner:start -->
<h1 align="center" id="circlepost-server">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/identity/dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/identity/light.svg">
    <img alt="CirclePost Server" src="docs/identity/light.png" width="100%">
  </picture>
</h1>
<!-- circlepost-banner:end -->

[![CI](https://github.com/ThorFuchs/CirclePost-Server/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/ThorFuchs/CirclePost-Server/actions/workflows/test.yml)
[![Protocol edition 0.1.0-draft.23](https://img.shields.io/badge/protocol-0.1.0--draft.23-9E1B5B.svg)](https://github.com/ThorFuchs/CirclePost-Spec)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

**A self-hosted CirclePost Delivery Service in Swift, with a monitor app for macOS.** It serves local development and the interop runs of the SDK, and [runs in a container](docs/guides/container.md) for a group of developers.

**A preview for developers, for test messages only.** No conformance, qualification or security claim. This project runs no public server.

## What CirclePost is

CirclePost lets a small group of two to eight people exchange messages privately. Such a group is called a Circle. There are no accounts, phone numbers or directories: members meet by scanning a QR code or typing a short code. Messages are end-to-end encrypted with MLS ([RFC 9420](https://www.rfc-editor.org/rfc/rfc9420)). The server in between, the Delivery Service, stores the encrypted messages for a limited time and keeps them in order. It cannot read them.

## How the repositories fit together

```text
app + CirclePost-SDK  --- HTTPS /v1 --->  Delivery Service
encrypts and signs                        stores and orders encrypted messages
                                          (CirclePost-Server or CirclePost-Cloudflare)

CirclePost-Spec defines what both sides must do.
```

| Repository | Role |
|---|---|
| [CirclePost-Spec](https://github.com/ThorFuchs/CirclePost-Spec) | The protocol: normative text, OpenAPI, test vectors and conformance catalogue |
| [CirclePost-SDK](https://github.com/ThorFuchs/CirclePost-SDK) | The client side: a Rust core with SDKs for Swift, Kotlin and Rust, a command line tool and demo chats |
| **CirclePost-Server** (this repository) | A self-hosted Delivery Service in Swift, and the Circle Monitor app for macOS |
| [CirclePost-Cloudflare](https://github.com/ThorFuchs/CirclePost-Cloudflare) | A Delivery Service on Cloudflare Workers and Durable Objects, with a setup page |
| [CirclePost](https://github.com/ThorFuchs/CirclePost) | The start page, and the [Playground](https://thorfuchs.github.io/CirclePost/playground/): a Mac app that runs the server and several people in one window |

The specification decides. A change to the protocol starts there as a numbered [erratum](https://github.com/ThorFuchs/CirclePost-Spec/blob/main/spec/errata/README.md), and the implementations follow.

The server is built on [Swift-SQLite](https://github.com/ThorFuchs/Swift-SQLite), [Swift-JSON](https://github.com/ThorFuchs/Swift-JSON) and [Hummingbird](https://github.com/hummingbird-project/hummingbird).

## Quick start

You need Linux or macOS with [Swift 6.4](https://www.swift.org/install/).

```bash
git clone https://github.com/ThorFuchs/CirclePost-Server.git
cd CirclePost-Server
swift build --package-path server --product circle-provider
server/.build/debug/circle-provider \
  --capabilities vendor/circlepost-spec/capabilities-core.json \
  --port 8080
```

The server listens on `http://127.0.0.1:8080` and prints one line for each request. On a Mac, `swift run --package-path monitor CircleMonitor` shows the same in a window.

## Use it in an app

An app can run the server inside itself, as Circle Monitor does. Add this repository as a package and use one of its products: `CircleMonitorKit` (start, stop and watch the server), `CircleProviderServer` (the HTTP server) or `CircleProvider` (the core without HTTP). Every version is a pre-release and can change the interface, so name an exact one:

```swift
.package(url: "https://github.com/ThorFuchs/CirclePost-Server.git", exact: "0.1.0")
```

## Documentation

- [Quick start](docs/guides/quick-start.md) with the output you should see
- [Circle Monitor](docs/monitor.md): what the server knows about a Circle, and what it does not
- [TLS on the local network](docs/guides/tls.md)
- [Client admission](docs/guides/admission.md)
- [Test clock and restart](docs/guides/test-clock.md)
- [Run it in a container](docs/guides/container.md), behind HTTPS and with an access token for each person
- [Look after a server](docs/guides/operate.md): access, updates, and why there is no backup
- [Options of circle-provider](docs/guides/options.md)
- [Differences from the Node harness](docs/guides/node-harness.md)

The [website](https://thorfuchs.github.io/CirclePost-Server/) shows the same pages for the main branch, together with the API reference. [docs/README.md](docs/README.md) says how to build it.

## Status

The server follows edition **0.1.0-draft.23** of the protocol with the errata up to CP-E13. All 235 conformance cases are NOT_RUN. There is no stable release, and a real phone has not been tried over TLS yet. A store that an earlier edition wrote is refused and never converted.

## In this repository

| Directory | Content |
|---|---|
| `Package.swift` | The package for apps: the three libraries, without tests and commands |
| [`server/`](server/README.md) | The Swift package: the core without HTTP, the HTTP server and the `circle-provider` command |
| [`monitor/`](monitor/README.md) | Circle Monitor for macOS, and the library behind it |
| `Dockerfile`, `deploy/` | The container image, and Compose with Caddy in front of it |
| `scripts/` | `container-check.sh` starts the image as the guide describes it, `build-monitor-app.sh` builds the app, `local-ca.sh` makes certificates for the local network, `package-consumer-check.sh` uses the package as an app does, `conformance-probes.sh` runs the probes and case adapters of the specification against the server |
| `vendor/circlepost-spec/` | Fixtures copied unchanged from CirclePost-Spec, with `SHA256SUMS` |
| [`docs/`](docs/README.md) | Guides, API overview and the site |

Run the tests with `swift test --package-path server` and `swift test --package-path monitor`. The SDK runs its [interop tests](https://github.com/ThorFuchs/CirclePost-SDK/blob/main/scripts/circle-s04-interop.sh) against a checkout of this repository. CI also runs the 19 portable probes and the case adapters of the specification against the server over HTTPS. The report lists each of the 166 Core cases with what was observed, or why nothing was. These are observations and qualify no case. The code came here from CirclePost-SDK at commit `ae342fe`, which is now in [CirclePost-SDK-Archive](https://github.com/ThorFuchs/CirclePost-SDK-Archive).

## Contribute

[CONTRIBUTING.md](CONTRIBUTING.md) says how to report something and which checks a change needs, the [changelog](CHANGELOG.md) what has changed. Weaknesses in security are [reported privately](SECURITY.md).
