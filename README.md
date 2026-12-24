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

**A self-hosted CirclePost Delivery Service in Swift, with a monitor app for macOS.** It serves local development and the interop runs of the SDK.

**Local development only.** No conformance, qualification or security claim; nothing is deployed.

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
| [CirclePost-SDK](https://github.com/ThorFuchs/CirclePost-SDK) | The client side: a Rust core with Swift and Kotlin SDKs, and a demo chat |
| **CirclePost-Server** (this repository) | A self-hosted Delivery Service in Swift, and the Circle Monitor app for macOS |
| [CirclePost-Cloudflare](https://github.com/ThorFuchs/CirclePost-Cloudflare) | A Delivery Service on Cloudflare Workers and Durable Objects, as a deployment example |

The specification decides. A change to the protocol starts there as a numbered [erratum](https://github.com/ThorFuchs/CirclePost-Spec/blob/main/spec/errata/README.md), and the implementations follow.

The server is built on [Swift-SQLite](https://github.com/ThorFuchs/Swift-SQLite), [Swift-JSON](https://github.com/ThorFuchs/Swift-JSON) and [Hummingbird](https://github.com/hummingbird-project/hummingbird).

## Contents

| Directory | Content |
|---|---|
| [`server/`](server/README.md) | Swift package `CircleProvider`: the HTTP-framework-free core (routing, request proof verification, formation, Core/Pull operations, SQLite store), the Hummingbird server and the `circle-provider` executable |
| [`monitor/`](monitor/README.md) | Circle Monitor: a SwiftUI app for macOS that runs the server in-process and shows Circles, members and requests; the `CircleMonitorKit` library is tested on Linux |
| `scripts/build-monitor-app.sh` | builds the monitor as an ad-hoc-signed macOS app bundle |
| `scripts/local-ca.sh` | makes a private CA and a server certificate for TLS on the local network |
| `vendor/` | the discovery fixture the tests and the monitor bundle use, and the shared wire boundary values and request cases the tests run |

## Status

Edition **0.1.0-draft.23** (erratum CP-E01: CirclePost names, labels, error codes and headers). The code moved here from CirclePost-SDK (`provider/` and `monitor/` at commit `ae342fe`, now in [CirclePost-SDK-Archive](https://github.com/ThorFuchs/CirclePost-SDK-Archive)) under CP-E01 §6, without its earlier history. A store of edition 0.1.0-draft.22 that holds Circles is refused, never migrated. `vendor/circlepost-spec/` holds the discovery fixture, `wire-boundaries.json` (CP-E09) and `http-request-cases.json` (CP-E10 to CP-E12), copied byte-exactly from CirclePost-Spec, with `SHA256SUMS`.

## Client admission (CP-CA-001)

`circle-provider --admission <config.json>` enables the candidate optional profile CP-CA-001: the `clientAdmission` capability, `POST /v1/admission/tokens` with the `enrollment-token` attester, and token redemption on first provision (and on activation when `required` names it). Token type 2 (RFC 9578, Blind RSA 2048, RSABSSA-SHA384-PSS-Deterministic) uses swift-crypto's `_RSA.BlindSigning` (BoringSSL). The App Attest and Android attesters are not implemented here. The configuration format is shared with the [Node harness of CirclePost-Cloudflare](https://github.com/ThorFuchs/CirclePost-Cloudflare/blob/main/local-provider/README.md):

```json
{"required":["provision"],"attesters":["enrollment-token"],
 "issuerKeys":[{"privateKey":"issuer.pem","notAfter":1893456000}],
 "issuance":{"maxTokensPerRequest":8,"tokensPerCredentialPerDay":20,"requestsPerMinute":600},
 "newCirclesPerHour":1000,
 "enrollmentTokens":[{"sha256":"<b64url SHA-256 of the token>","expiresAt":1893456000,"revoked":false}]}
```

`privateKey` is a PKCS#8 PEM file of an RSA 2048 key (`openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048`), relative to the configuration file. Only hashes of enrollment tokens are configured. The admission tables came with store schema version 4 and are additive. Profile status: candidate, no conformance claim; CP-CA-001 §9 stays NOT_RUN.

## TLS on the local network

Real devices reach the server over HTTPS. `circle-provider` can terminate TLS itself with `--tls-certificate` and `--tls-key` (TLS 1.2 or later, HTTP/1.1); it then is the CirclePost origin, so `--origin` must be the address the devices use:

    scripts/local-ca.sh ~/circlepost-ca my-mac.local
    swift run --package-path server circle-provider \
      --capabilities vendor/circlepost-spec/capabilities-core.json \
      --host 0.0.0.0 --port 8443 --origin https://my-mac.local:8443 \
      --tls-certificate ~/circlepost-ca/server.pem --tls-key ~/circlepost-ca/server-key.pem

Install `ca.pem` on each device and trust it there. The CA can only issue for the names given to the script and their subdomains (critical name constraints); keep `ca-key.pem` private all the same. Everything stays in the directory you name, outside the repository. Without the two options the server speaks plain HTTP and stands in for a TLS edge, for loopback use. Not yet run with a real device.

## Test

    swift test --package-path server
    swift test --package-path monitor

The SDK interop runs start `circle-provider` from a checkout of this repository; see [`scripts/circle-s04-interop.sh`](https://github.com/ThorFuchs/CirclePost-SDK/blob/main/scripts/circle-s04-interop.sh) in CirclePost-SDK.
