<!-- description: Move the clock forward to see messages and invitations expire, and reopen the database. -->
# Test clock and restart

Messages stay for days and some deadlines take hours. The test control moves the clock of the server forward, so you can see what happens then. It listens only on the loopback interface and is not part of the protocol.

<!-- run: background until "listen" -->
```bash
server/.build/debug/circle-provider \
  --capabilities vendor/circlepost-spec/capabilities-core.json \
  --port 8080 --control-port 8081 --dir ~/circlepost-store
```

```text
{"kind":"circlepost-s04-local-provider",…,"control":"http://127.0.0.1:8081",…}
```

## Move the clock

The clock counts in seconds since 1970. This moves it one day forward. It never moves back.

```bash
curl -s -d '{"advanceSeconds":86400}' http://127.0.0.1:8081/clock
```

```text
{"offset":86400,"now":…}
```

Clients keep the real time, so the server now refuses their requests as too old. [Circle Monitor](../monitor.md) shows what the new time did to each Circle.

## Reopen the database

This closes the database and opens it again, as after a restart, and keeps the clock:

```bash
curl -s -X POST http://127.0.0.1:8081/restart
```

```text
{"restarted":true,"now":…}
```

<!-- run: stop -->
```text
{"kind":"control","control":"POST /clock","status":200,"offset":86400,"now":…}
{"kind":"control","control":"POST /restart","status":200,"restarted":true,"now":…}
```

## After a real restart

The offset is gone after a new start, but the store remembers the last second it acted on. Until the real time has caught up, the server answers signed requests with 503, because it cannot tell which messages have expired. For a new try, take a new directory.

<!-- run: background until "listen" -->
```bash
server/.build/debug/circle-provider \
  --capabilities vendor/circlepost-spec/capabilities-core.json \
  --port 8080 --dir ~/circlepost-store
```

```text
circle-provider: the clock went back: it reads …, … s before the last observed second …; not serving until it catches up
{"kind":"circlepost-s04-local-provider",…}
```
