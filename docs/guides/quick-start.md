<!-- description: Build the server, start it on your computer and ask it what it offers. -->
# Quick start

You start the Delivery Service on your computer and ask it what it offers. You need Linux or macOS with Git, [Swift 6.4](https://www.swift.org/install/), curl and jq.

## Build it

<!-- run: not here, the clone, because CI has the checkout already -->
```bash
git clone https://github.com/ThorFuchs/CirclePost-Server.git
cd CirclePost-Server
```

All further commands on these pages run in that directory. The first build takes a few minutes.

<!-- run: last line -->
```bash
swift build --package-path server --product circle-provider
```

```text
Build complete! …
```

## Start it

<!-- run: background until "listen" -->
```bash
server/.build/debug/circle-provider \
  --capabilities vendor/circlepost-spec/capabilities-core.json \
  --port 8080
```

```text
{"kind":"circlepost-s04-local-provider","origin":"https://provider.example:8443","listen":"http://127.0.0.1:8080","dir":"…","conformance":"NOT_RUN","deployment":"NONE","implementation":"swift"}
```

The line says where the server listens and where it keeps its data. Without `--dir` that is a new temporary directory for every start. `origin` is the address that clients put into their signed requests, see [Options](options.md).

## Ask it something

Open a second terminal. This question needs no signature:

```bash
curl -s http://127.0.0.1:8080/v1/capabilities | jq '{version, members: .limits.maxMembers, secondsKept: .retention.maximumSeconds}'
```

```text
{
  "version": "0.1.0-draft.23",
  "members": 8,
  "secondsKept": 7776000
}
```

A request about a Circle must be signed by one of its members. An unsigned request gets the same answer for every address of a Circle, whether that Circle exists or not.

```bash
curl -s 'http://127.0.0.1:8080/v1/circles/AAAAAAAAAAAAAAAAAAAAAA/messages?after=0'
```

```text
{"type":"about:blank",…,"status":401,"code":"circlepost.authentication_required"}
```

## See what it noticed

The first terminal has one line for each answered request, never a payload or a key. Press Ctrl-C to stop the server.

<!-- run: stop -->
```text
{"kind":"request","method":"GET","target":"/v1/capabilities","status":200}
{"kind":"request","method":"GET","target":"/v1/circles/AAAAAAAAAAAAAAAAAAAAAA/messages?after=0","status":401,"code":"circlepost.authentication_required"}
```

## Next

- Let two people write to each other through this server: the [command line tool of the SDK](https://github.com/ThorFuchs/CirclePost-SDK) does the signing and the encryption.
- See the same in a window: [Circle Monitor](../monitor.md).
- The rules behind each answer are in the [protocol](https://github.com/ThorFuchs/CirclePost-Spec/blob/main/spec/CP-0001-circlepost-protocol.md).
