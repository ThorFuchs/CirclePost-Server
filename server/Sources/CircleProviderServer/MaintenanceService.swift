import CircleProvider
import ServiceLifecycle

/// Repeats `CircleProvider.maintain()` while the server runs. CP-RT-001 §4
/// asks for at least once per 24 hours; the default is hourly. The first run
/// is the one that opening the store does.
public struct MaintenanceService: Service {
    let provider: CircleProvider
    let interval: Duration
    let report: @Sendable (Result<MaintenanceReport, any Error>) -> Void

    public init(provider: CircleProvider, interval: Duration = .seconds(3600),
                report: @escaping @Sendable (Result<MaintenanceReport, any Error>) -> Void = { _ in }) {
        self.provider = provider
        self.interval = interval
        self.report = report
    }

    public func run() async throws {
        await cancelWhenGracefulShutdown {
            while (try? await Task.sleep(for: interval)) != nil {
                // A failed run is reported and tried again at the next interval.
                do { report(.success(try await provider.maintain())) } catch { report(.failure(error)) }
            }
        }
    }
}
