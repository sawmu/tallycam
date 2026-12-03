public enum Tally: String, Sendable {
  case program, preview, amber, standby, unknown, messagingOnly
}

public struct Flags: Equatable, Sendable {
  public let program: Bool?
  public let preview: Bool?
  public let amberEnabled: Bool
  public let amber: Bool?
  public init(_ program: Bool?, _ preview: Bool?, amberEnabled: Bool = false, amber: Bool? = nil) {
    self.program = program
    self.preview = preview
    self.amberEnabled = amberEnabled
    self.amber = amber
  }
  public var tally: Tally {
    guard let program else { return .unknown }
    if program { return .program }
    guard let preview else { return .unknown }
    if preview { return .preview }
    if amberEnabled {
      guard let amber else { return .unknown }
      if amber { return .amber }
    }
    return .standby
  }
}

/// Read a normalized observation in the owner's monotonic millisecond time domain.
public protocol SwitcherReading: Sendable {
  func health(at now: Int) -> (connected: Bool, reason: String)
  func result(input: String, at now: Int) -> (Tally, String)
}

/// A deterministic read-only adapter. Each accepted sample is a full input inventory.
/// A gap invalidates the current baseline. Recovery starts a new connection generation.
public struct MockSwitcher: SwitcherReading {
  public private(set) var generation = 0
  public private(set) var connected = false
  public private(set) var inputs: [String: Flags] = [:]
  private var lastSequence = 0
  private var observedAt: Int?
  public let leaseMs: Int

  public init(leaseMs: Int = 2_000) { self.leaseMs = leaseMs }
  @discardableResult public mutating func connect() -> Int {
    generation += 1
    connected = true
    lastSequence = 0
    inputs = [:]
    observedAt = nil
    return generation
  }
  public mutating func disconnect() {
    connected = false
    inputs = [:]
    observedAt = nil
  }
  public mutating func observe(
    _ values: [String: Flags], generation: Int, sequence: Int, at now: Int
  ) {
    guard connected, generation == self.generation, sequence > lastSequence else { return }
    guard sequence == lastSequence + 1, now >= (observedAt ?? 0) else {
      disconnect()
      return
    }
    inputs = values
    lastSequence = sequence
    observedAt = now
  }
  public func health(at now: Int) -> (connected: Bool, reason: String) {
    guard connected else { return (false, "disconnected") }
    guard let observedAt, now >= observedAt, now - observedAt < leaseMs else { return (true, "sourceStale") }
    return (true, "connected")
  }
  public func result(input: String, at now: Int) -> (Tally, String) {
    guard connected else { return (.unknown, "switcherDisconnected") }
    guard let observedAt, now >= observedAt, now - observedAt < leaseMs else {
      return (.unknown, "sourceStale")
    }
    guard let flags = inputs[input] else { return (.unknown, "inputMissing") }
    return (flags.tally, flags.tally == .unknown ? "flagsUnavailable" : "freshSource")
  }
}
