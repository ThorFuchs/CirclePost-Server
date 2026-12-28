# Changelog

All notable changes of the server and Circle Monitor. A version is a tag of this repository, and every version so far is a pre-release.

## Unreleased

**Changed**

- The guide for the container uses the published image, so nobody has to build it first.
- The website and the README call the server a preview for test messages, no longer "local development only", because it also runs in a container.

## 0.1.0 (2026-12-26)

The first pre-release: a preview for developers, not for conversations that have to stay private. All conformance cases are NOT_RUN.

**What is in it**

- `circle-provider`, a Delivery Service for protocol edition 0.1.0-draft.23, without Push.
- Circle Monitor, an app for macOS that runs the server and shows what it knows.
- The libraries `CircleProvider`, `CircleProviderServer` and `CircleMonitorKit` as a Swift package.
- The container image `ghcr.io/thorfuchs/circlepost-server:0.1.0` for amd64 and arm64, with Compose and Caddy for HTTPS.
- Optional TLS on the local network, and optional [client admission](docs/guides/admission.md) with a token for each person.
- Hourly cleanup of expired messages and Circles.

**What you should know first**

- The server stops answering for a Circle, or for the whole store, if the clock went back or stored rows do not fit together.
- A store that an earlier edition wrote is refused and never converted.
- There is no backup, on purpose. [Look after a server](docs/guides/operate.md) says why.
