<!-- description: A window into the server for macOS: Circles, members and requests, but never a message. -->
# Circle Monitor

Circle Monitor is an app for macOS 15 and later. It runs the server inside itself and shows what the server knows. Use it to see for yourself what a server learns about a Circle, and what it does not.

Circle Monitor is for clients that connect from outside. To try CirclePost without a client, take the [Playground](https://thorfuchs.github.io/CirclePost/playground/): a Mac app that runs the server and several people in one window.

The interface of Circle Monitor is in German for now. The text below each picture gives the English words.

## Start it

<!-- run: not here, the app, because it needs a Mac -->
```bash
swift run --package-path monitor CircleMonitor
```

`scripts/build-monitor-app.sh` builds an app you can double-click. It is signed for your own computer only and not notarized. The [README of the app](../monitor/README.md) lists its settings and options.

Then point a client at the address under *Lauscht* (listening on). By default that is `http://127.0.0.1:8787`, for the origin `https://provider.example:8443`.

## All requests

![The list of all requests with counters above it](images/circle-monitor-requests.png)

From left to right and top to bottom:

- **Provider, Läuft**: the server is running. Below it: the address it listens on, the test control, the origin and the data directory.
- **Alle Anfragen**: all requests. The boxes count requests, rejected requests, Circles, active Circles and stored messages.
- **The table**: time, Circle, member, operation, status and error code. *Head lesen* reads the end of the log, *Aktivierung* confirms the formation, and *Pull* fetches messages.
- **The line at the bottom**: only metadata; contents, keys and signatures are never shown. The offset of the test clock. Local development, no claim of conformance.

A 401 at the start of a Circle is normal: a member asked before the Circle was registered, and asks again.

## One Circle

![One Circle with its state, its members and its requests](images/circle-monitor-circle.png)

- **In Bildung**: the Circle is forming. Later it is *Aktiv* (active), and *Geschlossen* (closed) after a member has left.
- **The fields**: formation, created, formation ends; head, kept from, stored; requests, new messages, closed.
- **The members**: member ID, state, whether the member confirmed the formation, number of keys, a running change of keys, and stored messages. The star marks the member who created the Circle. *Ausstehend* means pending.

The pictures show an interop run of the SDK against build `eb4eeea`, with made-up data.

## What it never shows

Messages, message IDs, keys, signatures, nonces and the commitments of a formation. The app reads two things only: the stream of answered requests and a summary of the store. Neither holds any of these, and a test checks the summary.

That is also the limit of what this window tells you. The server does hold the encrypted messages and the public keys. The [protocol](https://github.com/ThorFuchs/CirclePost-Spec/blob/main/spec/THREAT-MODEL.md) says what somebody who runs a server could do with them.
