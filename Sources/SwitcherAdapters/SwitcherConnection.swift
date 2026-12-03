import Foundation

public enum AdapterTime {
  private static let origin = ContinuousClock.now
  public static var milliseconds: Int {
    let elapsed = origin.duration(to: .now).components
    return Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
  }
}

public actor SwitcherConnection {
  public let id: UUID
  public nonisolated let capabilities: AdapterCapabilities
  private let makeDriver: @Sendable () -> any SwitcherDriver
  private let pollMs: Int
  private let leaseMs: Int
  private var subscription: UUID?
  private var output: AsyncStream<AdapterState>.Continuation?
  private var worker: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  public private(set) var state: AdapterState

  public init(
    id: UUID, pollMs: Int = 250, leaseMs: Int = 2000,
    makeDriver: @escaping @Sendable () -> any SwitcherDriver
  ) throws {
    guard pollMs > 0, leaseMs > pollMs else { throw AdapterFault.configuration }
    self.id = id
    self.makeDriver = makeDriver
    self.capabilities = makeDriver().capabilities
    self.pollMs = pollMs
    self.leaseMs = leaseMs
    state = AdapterState(
      switcherID: id, generation: UUID(), sequence: 0, phase: .disconnected,
      sample: nil, fault: nil, observedAt: nil, leaseMs: leaseMs)
  }

  /// Uses an independent driver so a director can inspect inventory without touching the live stream.
  public func testConnection() async throws -> SwitcherSample { try await makeDriver().read() }

  /// One consumer per connection. Every event replaces the whole previous view.
  public func connect() -> AsyncStream<AdapterState> {
    disconnect()
    let token = UUID()
    subscription = token
    let pair = AsyncStream<AdapterState>.makeStream(bufferingPolicy: .bufferingNewest(1))
    output = pair.continuation
    output?.onTermination = { [weak self] reason in
      if case .cancelled = reason { Task { await self?.stop(token) } }
    }
    publish(.connecting, generation: UUID())
    worker = Task { await run(token) }
    return pair.stream
  }
  private func stop(_ token: UUID) { if subscription == token { disconnect() } }
  public func disconnect() {
    subscription = nil
    worker?.cancel()
    worker = nil
    watchdog?.cancel()
    watchdog = nil
    publish(.disconnected)
    output?.finish()
    output = nil
  }

  private func publish(
    _ phase: AdapterState.Phase, generation: UUID? = nil, sample: SwitcherSample? = nil,
    fault: AdapterFault? = nil, observedAt: Int? = nil
  ) {
    state = AdapterState(
      switcherID: id, generation: generation ?? state.generation,
      sequence: generation == nil ? state.sequence + 1 : 0, phase: phase,
      sample: sample, fault: fault, observedAt: observedAt, leaseMs: leaseMs)
    output?.yield(state)
  }

  private func run(_ token: UUID) async {
    var driver = makeDriver()
    var backoff = 500
    while subscription == token && !Task.isCancelled {
      let start = AdapterTime.milliseconds
      do {
        let sample = try await driver.read()
        guard subscription == token, !Task.isCancelled else { return }
        let now = AdapterTime.milliseconds
        let observed = sample.observationStartMs ?? start
        guard observed >= start, observed <= now else { throw AdapterFault.stale }
        let remaining = leaseMs - (now - observed)
        guard remaining > 0 else { throw AdapterFault.stale }
        publish(
          sample.restriction == nil ? .ready : .restricted, sample: sample,
          fault: sample.restriction, observedAt: observed)
        watchdog?.cancel()
        let sequence = state.sequence
        watchdog = Task {
          do { try await Task.sleep(for: .milliseconds(remaining)) } catch { return }
          if subscription == token && state.sequence == sequence {
            publish(.retrying, fault: .stale)
          }
        }
        backoff = 500
        try await Task.sleep(for: .milliseconds(pollMs))
      } catch {
        guard subscription == token, !Task.isCancelled else { return }
        watchdog?.cancel()
        let fault = error as? AdapterFault ?? .transport
        publish(fault.retryable ? .retrying : .failed, fault: fault)
        guard fault.retryable else {
          output?.finish()
          return
        }
        let delay = Int.random(in: (backoff / 2)...backoff)
        backoff = min(30_000, backoff * 2)
        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
        guard subscription == token else { return }
        driver = makeDriver()
        publish(.connecting, generation: UUID())
      }
    }
  }
}
