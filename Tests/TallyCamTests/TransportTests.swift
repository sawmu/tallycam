@testable import SessionCore
import Foundation
import TallyProtocol
import XCTest

@testable import Simulation

final class TransportTests: XCTestCase {
  func testSharedSnapshotTranscript() throws {
    let h = try SimHost()
    let c = try SimClient()
    try c.enroll(at: h)
    let script = try JSONDecoder().decode(JSON.self, from: fixture("sync-transcript.json"))
    for step in script["steps"].items {
      let f = h.response(step["type"].string!, step["payload"])
      var failure: String?
      do { try c.receive(f.encoded(), on: c.connection, now: 0, time: h.timestamp(0)) } catch let
        error as SimFailure
      { failure = error.description }
      XCTAssertEqual(failure, step["expectedError"].string)
      XCTAssertEqual(c.tally(script["cameraId"].string!).rawValue, step["expectedTally"].string)
    }
  }

  func testSlowDirectorGetsPagedReplacement() throws {
    let h = try SimHost()
    let writer = try SimClient(mode: "director")
    let slow = try SimClient(mode: "director")
    try writer.enroll(at: h)
    try slow.enroll(at: h)
    let previous = slow.stream
    for _ in 0..<40 {
      try writer.request(
        "resource.write",
        [
          "kind": "preset", "resourceId": .text(wireID()), "operation": "create",
          "expectedVersion": 0,
          "fields": ["name": "cue", "text": .text(String(repeating: "A", count: 2000))],
        ], at: h)
    }
    let frames = try slow.poll(h)
    XCTAssertNotEqual(slow.stream, previous)
    XCTAssertGreaterThanOrEqual(frames.filter { $0.type == "snapshot.page" }.count, 2)
    XCTAssertEqual(slow.records.values.filter { $0["kind"] == "preset" }.count, 40)
    for frame in frames { XCTAssertLessThanOrEqual(try frame.encoded().count, 65_536) }
  }

  func testRateLimitAndRecoveryAtNewWindow() throws {
    let h = try SimHost()
    let c = try SimClient()
    try c.enroll(at: h)
    let wire = try Wire()
    func attempt(_ token: String) throws -> Frame {
      let request = Frame(
        "auth.open", sender: c.id,
        payload: ["credential": .text(token), "requestedMode": "operator"],
        timestamp: h.timestamp(h.now))
      return try wire.decode(
        h.exchange(request.encoded(), connection: wireID(), endpoint: "simulated-peer")[0],
        from: .server)
    }
    for _ in 0..<8 {
      XCTAssertEqual(
        try attempt(String(repeating: "e", count: 64)).payload["code"], "unauthenticated")
    }
    XCTAssertEqual(try attempt(c.credential).payload["code"], "rateLimited")
    h.advance(60_000)
    XCTAssertEqual(try attempt(c.credential).type, "auth.ok")
  }
}
