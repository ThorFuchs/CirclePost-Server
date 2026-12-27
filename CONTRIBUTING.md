# Contributing

Thank you for your interest. CirclePost-Server is a pre-release that one person maintains in spare time, so an answer can take a while. Everyone here follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## Where to say what

- **A weakness in security:** never in a public issue. [SECURITY.md](SECURITY.md) says how to report it privately.
- **A bug or an idea:** open an issue. Search for an existing one first.
- **Something about the protocol:** it is decided in [CirclePost-Spec](https://github.com/ThorFuchs/CirclePost-Spec), not here. A gap or a contradiction in the text is an issue there.
- **A larger change:** open an issue before you write it, so that nobody works for nothing. A small fix can be a pull request right away.

## Check your change

You need Linux or macOS with [Swift 6.4](https://www.swift.org/install/).

| You changed | Run |
|---|---|
| Swift code | `swift test --package-path server` and `swift test --package-path monitor` |
| A `Package.swift` | `scripts/package-consumer-check.sh` on the commit. The one in the root repeats the libraries for apps |
| An HTTP answer | `scripts/conformance-probes.sh` with a checkout of CirclePost-Spec. The result is an observation and qualifies no case |
| `Dockerfile` or `deploy/` | `docker build -t circlepost-server .` and `scripts/container-check.sh` |
| Pages in `docs/` | [How the site is built](docs/README.md) |

## Pull requests

- One change for each pull request, against `main`. Say why, and link the issue.
- Say which checks you did not run. CI runs them all.
- Add a line under "Unreleased" in the [changelog](CHANGELOG.md) if somebody who uses this would notice the change.
- Write English in short sentences. Do not claim conformance, security or readiness for production.

Your contribution is under the [Apache License 2.0](LICENSE), like the rest (section 5 of the licence). There is no other agreement to sign.
