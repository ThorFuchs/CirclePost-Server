# circle-provider: local CirclePost development provider in Swift

A local provider for the CirclePost Core/Pull surface, written in Swift with
[Hummingbird 2](https://github.com/hummingbird-project/hummingbird),
[Swift-SQLite](https://github.com/ThorFuchs/Swift-SQLite) and
[Swift-JSON](https://github.com/ThorFuchs/Swift-JSON). It is a port of the Node
local provider harness in
[CirclePost-Cloudflare](https://github.com/ThorFuchs/CirclePost-Cloudflare/tree/main/local-provider), so that the SDKs and the
demo apps can run against a provider without Node.

**Local development only.** It makes no conformance, qualification or
security claim and is not deployed. The specification decides. The
[known differences](../docs/guides/node-harness.md) from the Node harness are
listed in the documentation.

It implements edition **0.1.0-draft.23** (CirclePost erratum E04): the formation
operations live under the client FormationID (`PUT /v1/formations/{formationID}`,
`POST /v1/formations/{formationID}/activation`,
`POST /v1/formations/{formationID}/formation-abort`); every other operation
stays under `/v1/circles/{circleID}`. The provider generates the CircleID
(16 CSPRNG octets, canonical base64url) at the first admitted provision and
returns it in every formation response; a repeated provision of the same
descriptor answers the same CircleID. The namespace keeps only current
records (FormationID -> CircleID, phase `reserved` or `committed`), counted
against `namespaceCapacity.maxLiveCircles`; there is no tombstone and no
lifetime ceiling. The capabilities fixture must be edition 0.1.0-draft.23,
with `namespaceCapacity` holding exactly `maxLiveCircles`. Optional client
admission (CP-CA-001) is off unless `--admission` configures it (see
[Client admission](../docs/guides/admission.md)).

## Layout

| Target | Content |
|---|---|
| `CircleProvider` | HTTP-framework-free core: routing (`classifyRawTarget`), the request proof profile (RFC 9421 Ed25519, RFC 9530 digest, nonce, proof time), the formation descriptor and its commitments (RFC 8785 through Swift-JSON), strict Ed25519 key validation, the Core/Pull operations and the SQLite store. `CircleProvider.handle(_:)` takes one raw request and answers it. `events` streams metadata about every answered request (Circle, operation, member, status, sequence, payload size), and `overview()` reads the Circles and their members (state, head, counters, active key ID); never contents, keys or commitments. The Circle Monitor app ([`monitor/`](../monitor/README.md)) shows both. |
| `CircleProviderServer` | Hummingbird adapter in front of the core: plain HTTP/1.1 that stands in for a TLS edge whose verifier view is the configured origin, as the Node listener does. Also the loopback test control listener. With `ServerTLS` the listener terminates TLS (1.2 or later) itself and rewrites no Host. |
| `circle-provider` | Command line, compatible with `server.mjs` |
| `CircleProviderTests` | Ed25519 edge cases and agreement with noble-curves, routing, strict JSON, in-process flows |

## Use it

- [Quick start](../docs/guides/quick-start.md)
- [All options](../docs/guides/options.md)
- [TLS on the local network](../docs/guides/tls.md)
- [Client admission](../docs/guides/admission.md)
- [Test clock and restart](../docs/guides/test-clock.md)
- [Differences from the Node harness](../docs/guides/node-harness.md)

The command prints the same start line as the Node harness (with
`"implementation":"swift"`). `scripts/circle-s04-interop.sh` in CirclePost-SDK
runs the interop suite against it with `CIRCLE_INTEROP_PROVIDER=swift`.
