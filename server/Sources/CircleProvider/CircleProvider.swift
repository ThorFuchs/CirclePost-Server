import Foundation
import SQLiteSwift
import Synchronization

/// Metadata about one answered request, for a monitor: which Circle, which
/// operation, which member, the outcome and sizes. Never a payload, a key, a
/// signature or a body.
public struct ProviderEvent: Sendable, Hashable {
    public var time: Int64
    public var method: String
    public var operation: String?
    public var circleID: String?
    public var memberID: String?
    public var status: Int
    public var problemCode: String?
    public var sequence: UInt64?
    public var payloadBytes: Int?
    public var circleState: String?
    /// The client FormationID of a formation route (provision, activation,
    /// formation-abort); `circleID` is then the Provider-assigned CircleID it
    /// resolved to, if any.
    public var formationID: String?

    public init(time: Int64, method: String, operation: String? = nil, circleID: String? = nil, memberID: String? = nil,
                status: Int, problemCode: String? = nil, sequence: UInt64? = nil, payloadBytes: Int? = nil,
                circleState: String? = nil, formationID: String? = nil) {
        self.time = time
        self.method = method
        self.operation = operation
        self.circleID = circleID
        self.memberID = memberID
        self.status = status
        self.problemCode = problemCode
        self.sequence = sequence
        self.payloadBytes = payloadBytes
        self.circleState = circleState
        self.formationID = formationID
    }
}

/// The local CirclePost development provider: answers raw HTTP requests from one
/// SQLite database in `directory`. Every request runs in one write
/// transaction, so requests are serialized as in the single-threaded Node
/// provider. Local development only: no conformance claim.
public actor CircleProvider {
    public nonisolated let capabilities: Capabilities
    public nonisolated let directory: String
    public nonisolated let events: AsyncStream<ProviderEvent>
    private let eventSink: AsyncStream<ProviderEvent>.Continuation
    private let clock: @Sendable () -> Int64
    private let keys = ValidatedKeys()
    /// The CircleID source; a CSPRNG, replaced only by tests.
    var generateCircleID: @Sendable () -> String = Engine.randomCircleID
    var database: SQLiteDatabase?
    /// Whether this opening of the store has been audited and cleaned.
    private var isMaintained = false
    /// Circles whose rows failed the last audit: 503 until one passes.
    private var quarantined: Set<String> = []

    /// - Parameters:
    ///   - capabilities: What the server offers, for one origin.
    ///   - directory: Where the database lies. It is made if needed.
    ///   - clock: The current UTC second (the control listener adds a
    ///     forward-only test offset).
    public init(capabilities: Capabilities, directory: String,
                clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) }) async throws {
        self.capabilities = capabilities
        self.directory = directory
        self.clock = clock
        (events, eventSink) = AsyncStream.makeStream(of: ProviderEvent.self, bufferingPolicy: .bufferingNewest(4096))
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        database = try await Self.open(directory)
        try await maintainBeforeServing()
    }

    /// Opens or creates the store. A store of another schema version (such
    /// as a draft.20 store) is refused with `StoreError`, never migrated.
    private static func open(_ directory: String) async throws -> SQLiteDatabase {
        let path = (directory as NSString).appendingPathComponent(Store.fileName)
        do {
            return try await SQLiteDatabase.open(SQLiteConfiguration(path: path), migrations: Store.migrations)
        } catch {
            let reason = error.underlying?.reason ?? error.reason ?? String(describing: error)
            throw StoreError(description: "cannot open the provider store \(path) (schema version \(Store.schemaVersion), "
                + "edition \(Capabilities.edition)): \(reason). Start with a fresh --dir.")
        }
    }

    public nonisolated var now: Int64 { clock() }

    /// A CirclePost problem answer for the edge (`code` without the `circlepost.` prefix).
    public nonisolated func problem(status: Int, code: String) -> ProviderResponse {
        .problem(Denial(status, code))
    }

    /// Closes the database and opens it again, like a provider process
    /// restart: nothing in memory survives.
    public func restart() async throws {
        await database?.close()
        database = nil
        isMaintained = false
        database = try await Self.open(directory)
        try await maintainBeforeServing()
    }

    public func close() async {
        await database?.close()
        database = nil
        eventSink.finish()
    }

    public func handle(_ request: ProviderRequest) async -> ProviderResponse {
        let now = clock()
        var event = ProviderEvent(time: now, method: request.method, status: 0)
        let response = await answer(request, event: &event)
        event.status = response.status
        event.problemCode = response.problemCode
        eventSink.yield(event)
        return response
    }

    private enum Outcome: Sendable {
        case answered(ProviderResponse, EventNote)
        case fault(String)
    }

    private func answer(_ request: ProviderRequest, event: inout ProviderEvent) async -> ProviderResponse {
        let route: Route
        do { route = try Routing.classify(method: request.method, target: request.target) }
        catch { return .problem(error) }
        event.operation = route.kind.rawValue
        if route.kind == .discovery {
            do { try Authentication.inspectDiscovery(request, offer: capabilities.offer) } catch { return .problem(error) }
            return .json(200, capabilities.discoveryBody)
        }
        if route.kind.isFormation { event.formationID = route.formationID }
        else if route.kind != .admissionTokens { event.circleID = route.circleID }
        if !isMaintained {
            do { try await maintainBeforeServing() } catch { return .problem(.unavailable) }
        }
        guard let database else { return .problem(.unavailable) }
        let quarantined = self.quarantined
        let offer = capabilities.offer, keys = self.keys, clock = self.clock, generate = generateCircleID
        let admission = capabilities.admission
        let outcome: Outcome
        do {
            outcome = try await database.writeOrRollback { (t: SQLiteTransaction) throws(SQLiteError) -> SQLiteTransactionOutcome<Outcome> in
                var engine = Engine(tx: Tx(t: t), offer: offer, now: clock(), keys: keys, generateCircleID: generate,
                                    admission: admission, quarantined: quarantined)
                do {
                    let response = try engine.run(request, route: route)
                    return .commit(.answered(response, engine.note))
                } catch let denial as Denial {
                    // Denials keep what the request already did (an expired
                    // formation, a consumed nonce), as in the Node provider.
                    return .commit(.answered(.problem(denial), engine.note))
                } catch let error as SQLiteError {
                    throw error
                } catch {
                    return .rollback(.fault(String(describing: error)))
                }
            }
        } catch {
            outcome = .fault(String(describing: error))
        }
        switch outcome {
        case .answered(let response, let note):
            if let circleID = note.circleID { event.circleID = circleID }
            event.memberID = note.memberID
            event.sequence = note.sequence
            event.payloadBytes = note.payloadBytes
            event.circleState = note.circleState
            return response
        case .fault(let reason):
            FileHandle.standardError.write(Data("circle-provider fault: \(reason)\n".utf8))
            return .problem(.unavailable)
        }
    }
}

extension CircleProvider {
    /// Overdue cleanup and the audit come before serving (CP-RT-001 §4).
    /// With a clock that went back neither can run: every proven request is
    /// then answered with 503, and the first one after the clock has caught
    /// up runs them.
    private func maintainBeforeServing() async throws {
        do { try await maintain() } catch let regression as ClockRegression {
            FileHandle.standardError.write(Data("circle-provider: \(regression)\n".utf8))
        }
    }

    /// Private maintenance, not reachable over HTTP: retires a terminal
    /// Circle once all its windows have ended, deleting its rows and its
    /// namespace record (no tombstone). See `RetirementOutcome`.
    public func retire(circleID: String) async throws -> RetirementOutcome {
        guard let database else { throw ProviderFault("the provider is closed") }
        let offer = capabilities.offer, keys = self.keys, clock = self.clock
        return try await database.writeOrRollback { (t: SQLiteTransaction) throws(SQLiteError) -> SQLiteTransactionOutcome<Result<RetirementOutcome, ProviderFault>> in
            var engine = Engine(tx: Tx(t: t), offer: offer, now: clock(), keys: keys)
            do {
                return .commit(.success(try engine.retire(circleID)))
            } catch let error as SQLiteError {
                throw error
            } catch {
                return .rollback(.failure(ProviderFault(String(describing: error))))
            }
        }.get()
    }

    /// The scheduled cleanup (CP-RT-001 §4: at least once per 24 hours, and
    /// overdue cleanup before serving): opening the store runs it, and
    /// `MaintenanceService` repeats it. One transaction per Circle, so
    /// requests are served in between. A Circle whose rows are inconsistent
    /// is counted, left as it is and not served; the others are still
    /// cleaned. Throws, and changes nothing, while the clock is behind the
    /// last observed second.
    @discardableResult
    public func maintain() async throws -> MaintenanceReport {
        guard let database else { throw ProviderFault("the provider is closed") }
        let offer = capabilities.offer, keys = self.keys, clock = self.clock
        // First of all, so that a clock that went back is no Circle's fault.
        try await database.writeOrRollback { (t: SQLiteTransaction) throws(SQLiteError) -> SQLiteTransactionOutcome<Result<Void, any Error>> in
            do {
                try Engine(tx: Tx(t: t), offer: offer, now: clock(), keys: keys).observeClock()
                return .commit(.success(()))
            } catch let error as SQLiteError {
                throw error
            } catch {
                return .rollback(.failure(error))
            }
        }.get()
        let ids = try await database.read { (t: SQLiteTransaction) throws(SQLiteError) -> [SQLiteRow] in
            try t.query("SELECT circle_id FROM circle_records ORDER BY circle_id")
        }.map { try $0.text("circle_id") }
        var report = MaintenanceReport()
        for id in ids {
            let result = try await database.writeOrRollback { (t: SQLiteTransaction) throws(SQLiteError) -> SQLiteTransactionOutcome<Result<MaintenanceReport, any Error>> in
                var engine = Engine(tx: Tx(t: t), offer: offer, now: clock(), keys: keys)
                do {
                    let done = try engine.maintain(id)
                    return .commit(.success(MaintenanceReport(expiredMessages: done.expiredMessages, retiredCircles: done.retired ? 1 : 0)))
                } catch let error as SQLiteError {
                    throw error
                } catch {
                    return .rollback(.failure(error))
                }
            }
            switch result {
            case .success(let done):
                report.expiredMessages += done.expiredMessages
                report.retiredCircles += done.retiredCircles
                quarantined.remove(id)
            case .failure(let regression as ClockRegression): throw regression
            case .failure(let fault):
                report.faultyCircles += 1
                quarantined.insert(id)
                FileHandle.standardError.write(Data("circle-provider maintenance fault: \(fault)\n".utf8))
            }
        }
        _ = try await database.writeOrRollback { (t: SQLiteTransaction) throws(SQLiteError) -> SQLiteTransactionOutcome<Void> in
            try AdmissionStore.expire(t, now: clock())
            return .commit(())
        }
        isMaintained = true
        return report
    }

    /// Replaces the CircleID source (tests only).
    func useCircleIDGenerator(_ generate: @escaping @Sendable () -> String) {
        generateCircleID = generate
    }
}

/// What one cleanup did: counts only, never an ID.
public struct MaintenanceReport: Sendable, Equatable {
    public var expiredMessages: Int64 = 0
    public var retiredCircles = 0
    /// Circles left alone, and not served, because their rows are inconsistent.
    public var faultyCircles = 0

    public init(expiredMessages: Int64 = 0, retiredCircles: Int = 0, faultyCircles: Int = 0) {
        self.expiredMessages = expiredMessages
        self.retiredCircles = retiredCircles
        self.faultyCircles = faultyCircles
    }
}

/// The provider store cannot be used, for example because it was written
/// for an earlier edition. The provider uses fresh stores only.
public struct StoreError: Error, CustomStringConvertible, Sendable {
    public var description: String
}

/// The provider's clock: this host's wall clock plus a forward-only test
/// offset that only the loopback control listener moves.
public final class ProviderClock: Sendable {
    private let offset = Mutex<Int64>(0)

    public init() {}

    public var now: Int64 { Int64(Date().timeIntervalSince1970) + offset.withLock { $0 } }

    /// Moves the clock forward by `seconds` and returns the new offset.
    @discardableResult
    public func advance(_ seconds: Int64) -> Int64 {
        offset.withLock { $0 += max(0, seconds); return $0 }
    }
}
