import SQLiteSwift

/// The provider's SQLite schema: one database for the whole namespace, every
/// Circle-scoped table keyed by circle_id. The Node provider keeps one file
/// per Circle plus a namespace file; the rows and their meaning are the same.
///
/// Schema version 2 (draft.22, CDA-E04) introduced a fresh-store schema: the
/// namespace holds only current records, FormationID -> Provider-generated
/// CircleID, with no tombstone and no lifetime ledger. A store written by an
/// earlier version (draft.20, user_version 1) is refused, never migrated.
/// Version 3 (draft.23, CP-E01) keeps the tables; a draft.22 store that holds
/// Circles is refused, because every label changed.
/// Version 4 adds the CP-CA-001 client admission tables (additive).
/// Version 5 adds the last observed second (additive).
/// Version 6 stores sequences as the whole UInt64 range (see `SequenceColumn`)
/// and converts the existing rows.
enum Store {
    static let fileName = "circle-provider.sqlite"
    /// The store's `PRAGMA user_version`.
    static let schemaVersion = 6

    static let migrations = [
        // Version 1 was the draft.20 schema (client-chosen CircleIDs and
        // permanent custody rows). A fresh file passes through this empty
        // step; a version 1 file never reaches version 2 (see below).
        SQLiteMigration(version: 1, name: "cda-local-provider-fresh") { (_: SQLiteTransaction) throws(SQLiteError) in },
        SQLiteMigration(version: 2, name: "cda-local-provider-draft22-e04") { (t: SQLiteTransaction) throws(SQLiteError) in
            let tables = try t.query("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")
            guard tables.isEmpty else {
                throw SQLiteError.invalidConfiguration(
                    "the store holds an earlier schema (draft.20); fresh stores only, no migration")
            }
            try t.executeScript(schema)
        },
        // Version 3 is CirclePost edition 0.1.0-draft.23 (CP-E01): the same
        // tables, but every label changed, so Circles formed under draft.22
        // cannot continue. An empty version 2 store passes; one that holds
        // Circles is refused, never migrated.
        SQLiteMigration(version: 3, name: "circlepost-local-server-draft23") { (t: SQLiteTransaction) throws(SQLiteError) in
            let rows = try t.query("SELECT 1 FROM circle_records LIMIT 1")
            guard rows.isEmpty else {
                throw SQLiteError.invalidConfiguration(
                    "the store holds Circles of edition 0.1.0-draft.22; fresh stores only, no migration")
            }
        },
        // Version 4: CP-CA-001 client admission state (empty until the
        // profile is configured).
        SQLiteMigration(version: 4, name: "circlepost-client-admission") { (t: SQLiteTransaction) throws(SQLiteError) in
            try t.executeScript(AdmissionStore.schema)
        },
        // Version 5: the last second this store acted on (CP-RT-001 §2). An
        // existing store starts from the latest time it has recorded.
        SQLiteMigration(version: 5, name: "circlepost-observed-clock") { (t: SQLiteTransaction) throws(SQLiteError) in
            try t.executeScript("""
                CREATE TABLE observed_clock(
                  singleton INTEGER PRIMARY KEY NOT NULL CHECK(singleton = 1),
                  last_second INTEGER NOT NULL CHECK(last_second >= 0)
                ) STRICT;
                INSERT INTO observed_clock(singleton,last_second) VALUES (1, max(
                  (SELECT coalesce(max(created_at),0) FROM circles),
                  (SELECT coalesce(max(closed_at),0) FROM circles),
                  (SELECT coalesce(max(stored_at),0) FROM messages),
                  (SELECT coalesce(max(consumed_at),0) FROM request_nonces),
                  (SELECT coalesce(max(departed_at),0) FROM leave_receipts)));
                CREATE TRIGGER observed_clock_forward BEFORE UPDATE ON observed_clock WHEN NEW.last_second < OLD.last_second
                  BEGIN SELECT RAISE(ABORT,'the observed clock never goes back'); END;
                """)
        },
        // Version 6: sequence columns hold n - 2^63 instead of n.
        SQLiteMigration(version: 6, name: "circlepost-uint64-sequences") { (t: SQLiteTransaction) throws(SQLiteError) in
            try t.executeScript("""
                ALTER TABLE circles RENAME COLUMN head_sequence TO old_head;
                ALTER TABLE circles RENAME COLUMN retention_floor TO old_floor;
                ALTER TABLE circles RENAME COLUMN final_head TO old_final;
                ALTER TABLE circles ADD COLUMN head_sequence INTEGER NOT NULL DEFAULT -9223372036854775808
                  CHECK(head_sequence < 9223372036854775807);
                ALTER TABLE circles ADD COLUMN retention_floor INTEGER NOT NULL DEFAULT -9223372036854775807
                  CHECK(retention_floor BETWEEN -9223372036854775807 AND head_sequence + 1);
                ALTER TABLE circles ADD COLUMN final_head INTEGER;
                UPDATE circles SET head_sequence = old_head + (-9223372036854775808),
                  retention_floor = old_floor + (-9223372036854775808), final_head = old_final + (-9223372036854775808);
                ALTER TABLE circles DROP COLUMN old_floor;
                ALTER TABLE circles DROP COLUMN old_head;
                ALTER TABLE circles DROP COLUMN old_final;
                ALTER TABLE messages RENAME TO old_messages;
                CREATE TABLE messages(
                  circle_id TEXT NOT NULL,
                  sequence INTEGER NOT NULL CHECK(sequence > -9223372036854775808 AND sequence < 9223372036854775807),
                  sender_member_id TEXT NOT NULL,
                  message_id TEXT NOT NULL,
                  payload BLOB NOT NULL CHECK(length(payload) BETWEEN 1 AND 65536),
                  payload_sha256 TEXT NOT NULL,
                  stored_at INTEGER NOT NULL,
                  PRIMARY KEY(circle_id, sequence),
                  UNIQUE(circle_id, sender_member_id, message_id)
                ) STRICT;
                INSERT INTO messages SELECT circle_id, sequence + (-9223372036854775808), sender_member_id, message_id,
                  payload, payload_sha256, stored_at FROM old_messages;
                DROP TABLE old_messages;
                CREATE INDEX messages_stored_at ON messages(circle_id, stored_at);
                """)
        },
    ]

    private static func idCheck(_ c: String) -> String {
        "length(\(c))=22 AND \(c) NOT GLOB '*[^A-Za-z0-9_-]*' AND substr(\(c),22,1) IN ('A','Q','g','w')"
    }

    static let schema = """
            CREATE TABLE circle_records(
              formation_id TEXT PRIMARY KEY NOT NULL CHECK(\(idCheck("formation_id"))),
              circle_id TEXT NOT NULL UNIQUE CHECK(\(idCheck("circle_id"))),
              phase TEXT NOT NULL CHECK(phase IN ('reserved','committed')),
              CHECK(circle_id <> formation_id)
            ) STRICT;
            CREATE TRIGGER record_insert_reserved BEFORE INSERT ON circle_records WHEN NEW.phase<>'reserved'
              BEGIN SELECT RAISE(ABORT,'first record must be reserved'); END;
            CREATE TRIGGER record_transition BEFORE UPDATE ON circle_records
              WHEN NEW.formation_id IS NOT OLD.formation_id OR NEW.circle_id IS NOT OLD.circle_id
                OR NOT (OLD.phase='reserved' AND NEW.phase='committed')
              BEGIN SELECT RAISE(ABORT,'invalid record transition'); END;
            CREATE TRIGGER record_delete_committed BEFORE DELETE ON circle_records WHEN OLD.phase<>'committed'
              BEGIN SELECT RAISE(ABORT,'uncertain reservation cannot be released'); END;
            CREATE TABLE circles(
              circle_id TEXT PRIMARY KEY NOT NULL REFERENCES circle_records(circle_id),
              circle_state TEXT NOT NULL CHECK(circle_state IN ('pending','active','closed')),
              formation_id TEXT NOT NULL UNIQUE,
              formation_profile TEXT NOT NULL,
              creator_member_id TEXT NOT NULL,
              formation_issued_at INTEGER NOT NULL,
              formation_expires_at INTEGER NOT NULL,
              formation_outcome TEXT NOT NULL CHECK(formation_outcome IN ('pending','activated','aborted','expired')),
              formation_abort_member_id TEXT,
              formation_context_commitment TEXT NOT NULL,
              roster_commitment TEXT NOT NULL,
              formation_descriptor_jcs BLOB NOT NULL,
              provision_jcs BLOB NOT NULL,
              head_sequence INTEGER NOT NULL DEFAULT 0 CHECK(head_sequence >= 0),
              retention_floor INTEGER NOT NULL DEFAULT 1 CHECK(retention_floor BETWEEN 1 AND head_sequence + 1),
              closed_at INTEGER,
              final_head INTEGER,
              retained_message_count INTEGER NOT NULL DEFAULT 0,
              retained_payload_bytes INTEGER NOT NULL DEFAULT 0,
              created_at INTEGER NOT NULL
            ) STRICT;
            CREATE TABLE members(
              circle_id TEXT NOT NULL REFERENCES circles(circle_id),
              member_id TEXT NOT NULL,
              initial_key_id TEXT NOT NULL,
              member_state TEXT NOT NULL CHECK(member_state IN ('pending','active','departed')),
              PRIMARY KEY(circle_id, member_id)
            ) STRICT;
            CREATE TABLE member_keys(
              circle_id TEXT NOT NULL,
              member_id TEXT NOT NULL,
              key_id TEXT NOT NULL,
              public_key BLOB NOT NULL CHECK(length(public_key) = 32),
              key_state TEXT NOT NULL CHECK(key_state IN ('pending','active','retired','expired','revoked')),
              registered_at INTEGER NOT NULL,
              activated_at INTEGER,
              retired_at INTEGER,
              PRIMARY KEY(circle_id, member_id, key_id),
              FOREIGN KEY(circle_id, member_id) REFERENCES members(circle_id, member_id)
            ) STRICT;
            CREATE UNIQUE INDEX member_keys_material ON member_keys(circle_id, public_key);
            CREATE UNIQUE INDEX member_keys_one_active ON member_keys(circle_id, member_id) WHERE key_state = 'active';
            CREATE TABLE rotations(
              circle_id TEXT NOT NULL,
              member_id TEXT NOT NULL,
              new_key_id TEXT NOT NULL,
              old_key_id TEXT NOT NULL,
              rotation_state TEXT NOT NULL CHECK(rotation_state IN ('pending','confirmed','expired','cancelled')),
              created_at INTEGER NOT NULL,
              expires_at INTEGER NOT NULL CHECK(expires_at = created_at + 3600),
              confirmed_at INTEGER,
              PRIMARY KEY(circle_id, member_id, new_key_id)
            ) STRICT;
            CREATE UNIQUE INDEX rotations_one_pending ON rotations(circle_id, member_id) WHERE rotation_state = 'pending';
            CREATE TABLE formation_confirmations(
              circle_id TEXT NOT NULL,
              member_id TEXT NOT NULL,
              initial_key_id TEXT NOT NULL,
              confirmed_at INTEGER NOT NULL,
              PRIMARY KEY(circle_id, member_id)
            ) STRICT;
            CREATE TABLE resource_windows(
              circle_id TEXT NOT NULL,
              member_id TEXT NOT NULL,
              minute_bucket INTEGER NOT NULL,
              data_count INTEGER NOT NULL,
              control_count INTEGER NOT NULL,
              day_bucket INTEGER NOT NULL,
              new_appends INTEGER NOT NULL,
              PRIMARY KEY(circle_id, member_id)
            ) STRICT;
            CREATE TABLE request_nonces(
              circle_id TEXT NOT NULL,
              member_id TEXT NOT NULL,
              key_id TEXT NOT NULL,
              nonce TEXT NOT NULL,
              expires_at INTEGER NOT NULL,
              consumed_at INTEGER NOT NULL,
              PRIMARY KEY(circle_id, member_id, key_id, nonce)
            ) STRICT;
            CREATE INDEX request_nonces_expiry ON request_nonces(circle_id, expires_at);
            CREATE TABLE leave_receipts(
              circle_id TEXT NOT NULL,
              member_id TEXT NOT NULL,
              authorizing_key_id TEXT NOT NULL,
              departed_at INTEGER NOT NULL,
              receipt_expires_at INTEGER NOT NULL CHECK(receipt_expires_at = departed_at + 86400),
              PRIMARY KEY(circle_id, member_id)
            ) STRICT;
            CREATE TABLE messages(
              circle_id TEXT NOT NULL,
              sequence INTEGER NOT NULL CHECK(sequence >= 1),
              sender_member_id TEXT NOT NULL,
              message_id TEXT NOT NULL,
              payload BLOB NOT NULL CHECK(length(payload) BETWEEN 1 AND 65536),
              payload_sha256 TEXT NOT NULL,
              stored_at INTEGER NOT NULL,
              PRIMARY KEY(circle_id, sequence),
              UNIQUE(circle_id, sender_member_id, message_id)
            ) STRICT;
            CREATE INDEX messages_stored_at ON messages(circle_id, stored_at);
            """
}

/// Sequence, head and floor are UInt64 on the wire (CP-0001 Appendix G.1), and
/// SQLite integers are signed. A sequence column holds n - 2^63: exact over
/// the whole range, in the same order, and `+ 1` means the same.
enum SequenceColumn {
    static func encode(_ n: UInt64) -> Int64 { Int64(bitPattern: n ^ (1 << 63)) }
    static func decode(_ stored: Int64) -> UInt64 { UInt64(bitPattern: stored) ^ (1 << 63) }
}

extension SQLiteValue {
    static func sequence(_ n: UInt64) -> SQLiteValue { .integer(SequenceColumn.encode(n)) }
}

/// Row access inside one transaction; a missing or mistyped column is a
/// provider fault (503), never a client error.
struct Tx {
    let t: SQLiteTransaction

    func rows(_ sql: String, _ args: [SQLiteValue] = []) throws -> [SQLiteRow] {
        try t.query(sql, args)
    }

    func row(_ sql: String, _ args: [SQLiteValue] = []) throws -> SQLiteRow? {
        let r = try rows(sql, args)
        guard r.count <= 1 else { throw ProviderFault("ambiguous row: \(sql)") }
        return r.first
    }

    func one(_ sql: String, _ args: [SQLiteValue] = []) throws -> SQLiteRow {
        guard let r = try row(sql, args) else { throw ProviderFault("missing row: \(sql)") }
        return r
    }

    func exists(_ sql: String, _ args: [SQLiteValue] = []) throws -> Bool { try !rows(sql, args).isEmpty }

    func exec(_ sql: String, _ args: [SQLiteValue] = []) throws { _ = try t.execute(sql, args) }

    func count(_ sql: String, _ args: [SQLiteValue] = []) throws -> Int64 { try one(sql, args).int("n") }
}

extension SQLiteRow {
    func int(_ name: String) throws -> Int64 {
        guard case .integer(let v) = self[name] else { throw ProviderFault("column \(name) is not an integer") }
        return v
    }

    func optionalInt(_ name: String) throws -> Int64? {
        switch self[name] {
        case .null: return nil
        case .integer(let v): return v
        default: throw ProviderFault("column \(name) is not an integer or NULL")
        }
    }

    func sequence(_ name: String) throws -> UInt64 { SequenceColumn.decode(try int(name)) }

    func optionalSequence(_ name: String) throws -> UInt64? { try optionalInt(name).map(SequenceColumn.decode) }

    func text(_ name: String) throws -> String {
        guard case .text(let v) = self[name] else { throw ProviderFault("column \(name) is not text") }
        return v
    }

    func optionalText(_ name: String) throws -> String? {
        switch self[name] {
        case .null: return nil
        case .text(let v): return v
        default: throw ProviderFault("column \(name) is not text or NULL")
        }
    }

    func blob(_ name: String) throws -> [UInt8] {
        guard case .blob(let v) = self[name] else { throw ProviderFault("column \(name) is not a BLOB") }
        return v
    }
}
