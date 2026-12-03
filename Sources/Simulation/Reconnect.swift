/// Inject a sample in [0, 1] to reproduce a fleet reconnect schedule in a transcript.
public struct Reconnect: Sendable {
  public private(set) var attempts = 0
  public init() {}
  public mutating func delayMs(reason: String, sample: Double) -> Int? {
    guard ["unavailable", "disconnected", "leaseExpired", "resync", "staleEpoch"].contains(reason)
    else { return nil }
    let ceiling = min(30_000, 500 << min(6, attempts))
    attempts = min(6, attempts + 1)
    return Int(Double(ceiling) * min(1, max(0, sample)))
  }
  public mutating func healthy(for milliseconds: Int) {
    if milliseconds >= 10_000 { attempts = 0 }
  }
}
