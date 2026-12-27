<!-- description: Where this server and the Node harness of CirclePost-Cloudflare do the same thing in another way. -->
# Differences from the Node harness

CirclePost-Cloudflare has a [local harness for Node](https://github.com/ThorFuchs/CirclePost-Cloudflare/tree/main/local-provider). It is older, and this server began as a port of it. The specification decides for both.

The wire behaviour is meant to be the same. These are the known differences:

1. **Storage.** One SQLite database for the whole namespace, with a
   `circle_id` column, instead of one file per Circle plus a namespace file.
   The namespace records (`circle_records`) live in the same database.
2. **One transaction per request.** The Node harness admits a request
   (nonce, rate counter) and executes it in two cuts. Here both run in one
   write transaction that commits on every CirclePost answer, including denials. Only
   an internal fault rolls back; its nonce is then not consumed. A first
   provision reserves and commits its namespace record in that one
   transaction, so no uncertain `reserved` record survives a fault (the Node
   harness keeps one, with its live slot, after an execution loss).
3. **Smaller self-audit.** Two checks fail closed with `503
   circlepost.delivery_service_unavailable`:
   - *Clock* (CP-RT-001 §2): the store keeps the last second it acted on, one
     value for all its Circles. While the clock reads less, no proven request
     is served and no cleanup runs; service resumes by itself once the clock
     has caught up. A clock that was far ahead therefore blocks the store for
     that long. That includes the test clock: a kept `--dir` does not serve
     after a restart that loses the advanced offset. A forward jump is not
     detected.
   - *Log and counters* (CP-RL-001 §4): opening the store and every cleanup
     compare each Circle's head, floor and retained totals with its message
     rows. A Circle that differs is not served or changed; the others are.

   The schema catalog pin, the per-Circle offer pin, the formation snapshot
   recheck and execution revocation are not ported. This provider is the only
   writer of its own database.
4. **Retention expiry** removes every due message in one transaction. The
   Node harness removes them in transactions of 128 rows, at most 128 of them
   per request, and answers 503 while more remain.
   Besides that, a cleanup (`CircleProvider.maintain()`) runs when the store
   opens and then every hour (CP-RT-001 §4): it expires messages, rotations,
   nonces, due formations and admission state of Circles nobody reads, and
   retires Circles. It removes rows; free database pages, the WAL and backups
   are not erased.
5. **Sequences** cover the full wire range up to 2^64−2. SQLite integers are
   signed, so a sequence column holds the value minus 2^63 (schema version 6;
   an earlier store is converted when it opens). The Node harness keeps
   decimal strings.
6. **Retirement** is part of that cleanup, and also the private call
   `CircleProvider.retire(circleID:)`; neither is reachable over HTTP. Once every window of a terminal Circle has ended (retention after
   closure, Leave receipts, the formation grace E+300, nonces) it deletes all
   the Circle's rows and its namespace record in one transaction: no tombstone,
   the live slot is released, and a later provision of the same FormationID
   creates an unrelated Circle with a new CircleID. The Node harness does this
   in bounded batches with a per-Circle retirement seal.
7. **Signature verification** uses CryptoKit/BoringSSL (cofactorless
   RFC 8032), where the Node harness uses noble-curves with `zip215: false`.
   Both accept every signature an honest signer makes; they can disagree only
   on crafted signatures. The strict public key check itself (canonical
   encoding, not the identity, prime-order subgroup) is implemented here,
   because CryptoKit offers none. It agrees with noble-curves 2.4.0 on 640
   recorded vectors (`Tests/CircleProviderTests/Vectors`).
8. **HTTP edge.** SwiftNIO parses HTTP/1.1. It refuses some malformed framing
   itself, with a 400 without a Problem body, and closes the connection
   (CP-AP-001 §13 allows that). The provider checks the rest.
9. **Push** is not offered. `PUT` and `DELETE
   /v1/circles/{circleID}/push-subscriptions/{subscriptionID}` answer
   `501 circlepost.feature_unavailable`, after the proof, membership,
   lifecycle, nonce and rate checks (CP-0001 §7.8), as in the Node
   harness.
