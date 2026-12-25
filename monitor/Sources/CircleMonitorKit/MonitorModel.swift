import CircleProvider
import Foundation
import Observation

/// The monitor's state for the user interface: the provider's run state,
/// the Circle overview and the request log. It runs on the main actor; the
/// provider runs in its own actor.
@MainActor @Observable
public final class MonitorModel {
    public enum Phase: Equatable {
        case stopped
        case starting
        case running(ProviderSession)
        case stopping
        case failed(String)

        public var isRunning: Bool { if case .running = self { true } else { false } }
        public var session: ProviderSession? { if case .running(let s) = self { s } else { nil } }
    }

    public var settings: MonitorSettings
    public private(set) var phase: Phase = .stopped
    public private(set) var overview: ProviderOverview?
    public private(set) var log: ActivityLog
    /// The forward-only test offset of the provider clock.
    public private(set) var clockOffset: Int64 = 0
    /// Why the last action or overview refresh failed, for an alert. A new
    /// restart of the database or move of the clock clears it first, so that
    /// afterwards it belongs to that action.
    public var lastError: String?

    /// The language of the texts in `phase` and `lastError`.
    public let language: Labels.Language

    private let host = ProviderHost()
    private let capabilities: () throws -> [UInt8]
    private let requestLog: @Sendable (RequestLogEntry) -> Void
    private var eventTask: Task<Void, Never>?
    private var refreshScheduled = false
    /// Restarts of the database: how many began, and how many still run.
    private var restartsBegun = 0
    private var restartsRunning = 0

    public init(settings: MonitorSettings = MonitorSettings(), logCapacity: Int = 5000,
                language: Labels.Language = .german,
                capabilities: @escaping () throws -> [UInt8] = { ProviderHost.bundledCapabilities() },
                requestLog: @escaping @Sendable (RequestLogEntry) -> Void = { _ in }) {
        self.settings = settings
        self.language = language
        self.log = ActivityLog(capacity: logCapacity)
        self.capabilities = capabilities
        self.requestLog = requestLog
    }

    public func start() async {
        switch phase {
        case .stopped, .failed: break
        default: return
        }
        phase = .starting
        log.clear()
        overview = nil
        clockOffset = 0
        do {
            let (session, events) = try await host.start(settings, capabilities: try capabilities(), requestLog: requestLog)
            phase = .running(session)
            eventTask = Task { [weak self] in
                for await event in events { self?.ingest(event) }
            }
            await refresh()
        } catch {
            phase = .failed(Labels.error(error, in: language))
        }
    }

    public func stop() async {
        guard phase.isRunning else { return }
        phase = .stopping
        await host.stop()
        await eventTask?.value
        eventTask = nil
        phase = .stopped
    }

    /// Closes and reopens the provider's database, like a process restart.
    public func restartStore() async {
        await perform {
            self.restartsBegun += 1
            self.restartsRunning += 1
            defer { self.restartsRunning -= 1 }
            try await self.host.restartStore()
        }
    }

    public func advanceClock(by seconds: Int64) async {
        await perform { self.clockOffset = try await self.host.advanceClock(by: seconds) }
    }

    public func clearLog() {
        log.clear()
    }

    /// Reads the Circle overview again. While the database is closed for a
    /// restart there is nothing to read; the restart refreshes at its end.
    public func refresh() async {
        guard phase.isRunning, restartsRunning == 0 else { return }
        let begun = restartsBegun
        do {
            overview = try await host.overview()
        } catch {
            // A restart or a stop meanwhile has closed the database.
            guard begun == restartsBegun, phase.isRunning else { return }
            lastError = Labels.error(error, in: language)
        }
    }

    /// Records one event and schedules one overview refresh for a burst.
    func ingest(_ event: ProviderEvent) {
        log.record(event)
        guard !refreshScheduled else { return }
        refreshScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            self.refreshScheduled = false
            await self.refresh()
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) async {
        lastError = nil
        do {
            try await action()
            await refresh()
        } catch {
            lastError = Labels.error(error, in: language)
        }
    }
}
