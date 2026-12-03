import Foundation
import SwitcherAdapters
import TallyDomain
import XCTest

private actor Script {
  enum Step: Sendable {
    case sample(SwitcherSample)
    case failure(AdapterFault)
    case slow(Int, SwitcherSample)
  }
  private var steps: [Step]
  private(set) var reads = 0
  init(_ steps: [Step]) { self.steps = steps }
  func next() async throws -> SwitcherSample {
    reads += 1
    let step = steps.count > 1 ? steps.removeFirst() : steps[0]
    switch step {
    case .failure(let fault): throw fault
    case .sample(let sample): return sample
    case .slow(let ms, let sample):
      // Model a vendor callback that cannot be cancelled once a read has begun.
      await withCheckedContinuation { continuation in
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(ms)) {
          continuation.resume()
        }
      }
      return sample
    }
  }
}

@MainActor final class ConnectionTests: XCTestCase {
  private func sample(_ live: Bool) -> SwitcherSample {
    SwitcherSample(build: "mock", inputs: ["1": .init(name: "Camera", flags: Flags(live, !live))])
  }
  private func wait(_ connection: SwitcherConnection, for phase: AdapterState.Phase) async throws
    -> AdapterState
  {
    let until = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < until {
      let state = await connection.state
      if state.phase == phase { return state }
      try await Task.sleep(for: .milliseconds(2))
    }
    throw AdapterFault.timeout
  }

  func testTransportFailureInvalidatesThenRecoversInNewGeneration() async throws {
    let script = Script([.sample(sample(true)), .failure(.transport), .sample(sample(false))])
    let connection = try SwitcherConnection(id: UUID(), pollMs: 40, leaseMs: 500) {
      MockDriver { try await script.next() }
    }
    let stream = await connection.connect()
    defer { withExtendedLifetime(stream) {} }
    let before = try await wait(connection, for: .ready)
    let failed = try await wait(connection, for: .retrying)
    XCTAssertEqual(failed.fault, .transport)
    XCTAssertNil(failed.sample)
    XCTAssertEqual(failed.result(input: "1", at: AdapterTime.milliseconds).0, .unknown)
    let after = try await wait(connection, for: .ready)
    XCTAssertNotEqual(after.generation, before.generation)
    XCTAssertEqual(after.result(input: "1", at: AdapterTime.milliseconds).0, .preview)
    await connection.disconnect()
  }

  func testLeaseExpiresWhileReadPendingAndOldCallbackIsFenced() async throws {
    let script = Script([.sample(sample(true)), .slow(240, sample(true)), .sample(sample(false))])
    let connection = try SwitcherConnection(id: UUID(), pollMs: 15, leaseMs: 90) {
      MockDriver { try await script.next() }
    }
    let first = await connection.connect()
    let expired = try await wait(connection, for: .retrying)
    XCTAssertEqual(expired.fault, .stale)
    XCTAssertNil(expired.sample)
    let next = await connection.connect()
    let recovered = try await wait(connection, for: .ready)
    try await Task.sleep(for: .milliseconds(260))
    let latest = await connection.state
    XCTAssertEqual(recovered.generation, latest.generation)
    XCTAssertEqual(latest.result(input: "1", at: AdapterTime.milliseconds).0, .preview)
    await connection.disconnect()
    let stopped = await connection.state
    XCTAssertEqual(stopped.phase, .disconnected)
    withExtendedLifetime((first, next)) {}
  }

  func testAccessDeniedStopsAndConnectionTestIsIndependent() async throws {
    let script = Script([.failure(.accessDenied), .sample(sample(true))])
    let connection = try SwitcherConnection(id: UUID()) { MockDriver { try await script.next() } }
    let stream = await connection.connect()
    for await _ in stream {}
    let failed = await connection.state
    XCTAssertEqual(failed.phase, .failed)
    XCTAssertEqual(failed.fault, .accessDenied)
    let probe = try await connection.testConnection()
    XCTAssertEqual(probe.inputs["1"]?.flags.tally, .program)
    let current = await connection.state
    XCTAssertEqual(current.phase, .failed)
    XCTAssertEqual(current.sequence, failed.sequence)
    await connection.disconnect()
  }
}
