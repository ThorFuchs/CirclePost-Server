# CirclePost-Server

A self-hosted CirclePost Delivery Service in Swift, for local development and the SDK interop runs. It implements the CirclePost Protocol specified in [CirclePost-Spec](https://github.com/ThorFuchs/CirclePost-Spec); it is not part of the specification.

| Directory | Content |
|---|---|
| [`server/`](server/README.md) | Swift package `CircleProvider`: the HTTP-framework-free core (routing, request proof verification, formation, Core/Pull operations, SQLite store), the Hummingbird server and the `circle-provider` executable |
| [`monitor/`](monitor/README.md) | Circle Monitor: a SwiftUI app for macOS that runs the server in-process and shows Circles, members and requests; the `CircleMonitorKit` library is tested on Linux |
| `scripts/build-monitor-app.sh` | builds the monitor as an ad-hoc-signed macOS app bundle |
| `scripts/local-ca.sh` | makes a private CA and a server certificate for TLS on the local network |
| `vendor/` | the discovery fixture the tests and the monitor bundle use, and the shared wire boundary values the tests run |

**Local development only.** No conformance, qualification or security claim; nothing is deployed.

## Status

Edition **0.1.0-draft.23** (erratum CP-E01: CirclePost names, labels, error codes and headers). The code moved here from CirclePost-SDK (`provider/` and `monitor/` at SDK commit `ae342fe`) under CP-E01 §6; the SDK repository uses SHA-256 Git objects, so its history could not be carried over. A store of edition 0.1.0-draft.22 that holds Circles is refused, never migrated. `vendor/circlepost-spec/` holds the discovery fixture, `wire-boundaries.json` (CP-E09) and `http-request-cases.json` (CP-E10 to CP-E12), copied byte-exactly from CirclePost-Spec, with `SHA256SUMS`.

## Client admission (CP-CA-001)

`circle-provider --admission <config.json>` enables the candidate optional profile CP-CA-001: the `clientAdmission` capability, `POST /v1/admission/tokens` with the `enrollment-token` attester, and token redemption on first provision (and on activation when `required` names it). Token type 2 (RFC 9578, Blind RSA 2048, RSABSSA-SHA384-PSS-Deterministic) uses swift-crypto's `_RSA.BlindSigning` (BoringSSL). The App Attest and Android attesters are not implemented here. The configuration format is shared with the Node harness of CirclePost-Cloudflare:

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

The SDK interop runs start `circle-provider` from a checkout of this repository; see CirclePost-SDK `scripts/circle-s04-interop.sh`.
