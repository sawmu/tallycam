@testable import SessionCore
import Foundation
import TallyDomain
import TallyProtocol
import XCTest

@testable import Simulation

final class SessionTests: XCTestCase {
  func testMultipleAssignedCamerasSurviveRestart() throws {
    let host = try SimHost()
    let director = try SimClient(mode: "director")
    let first = try SimClient()
    let second = try SimClient()
    for client in [director, first, second] { try client.enroll(at: host) }
    func write(_ kind: String, _ id: String, _ version: Int, _ fields: JSON) throws {
      try director.request("resource.write", [
        "kind": .text(kind), "resourceId": .text(id), "expectedVersion": .number(version),
        "operation": version == 0 ? "create" : "update", "fields": fields,
      ], at: host)
    }
    let a = wireID(), b = wireID()
    for id in [a, b] { try write("camera", id, 0, ["name": "Camera", "source": nil]) }
    try write("assignment", first.id, 0, ["cameraId": .text(a)])
    try write("assignment", second.id, 0, ["cameraId": .text(a)])
    try write("assignment", second.id, 1, ["cameraId": .text(b)])
    let restored = try SimHost(checkpoint: host.checkpoint())
    try first.connect(to: restored)
    try second.connect(to: restored)
    XCTAssertEqual(restored.assigned(first.id), a)
    XCTAssertEqual(restored.assigned(second.id), b)
  }

  func testIntegratedFleet() throws {
    let result = try Trial.run(devices: 8)
    XCTAssertEqual(result.receipts, 7)
    XCTAssertEqual(result.samples.count, 96)
  }

  func testPairingExpiryOneUseAndSocketIdentity() throws {
    let h = try SimHost()
    let c = try SimClient()
    let other = try SimClient()
    let (inv, secret) = h.invite()
    let p: JSON = [
      "inviteId": .text(inv), "inviteSecret": .text(secret), "deviceName": "Test",
      "credential": .text(c.credential),
    ]
    try c.request("pair.claim", p, at: h)
    XCTAssertThrowsError(try other.request("pair.claim", p, at: h))
    try c.connect(to: h)
    let (expired, token) = h.invite()
    h.advance(120_000)
    XCTAssertThrowsError(
      try other.request(
        "pair.claim",
        [
          "inviteId": .text(expired), "inviteSecret": .text(token),
          "deviceName": "late", "credential": .text(other.credential),
        ], at: h))
    let bad = try SimClient(id: c.id)
    XCTAssertThrowsError(try bad.connect(to: h))
    let elevated = try SimClient(mode: "director", id: c.id, credential: c.credential)
    XCTAssertThrowsError(try elevated.connect(to: h))
    try c.connect(to: h)
    let old = c.connection
    try c.connect(to: h)
    let f = Frame(
      "heartbeat.ping", sender: c.id, session: h.session, epoch: h.epoch, payload: ["nonce": "a"],
      timestamp: h.timestamp(0))
    let wire = try Wire()
    let error = try wire.decode(h.exchange(f.encoded(), connection: old)[0], from: .server)
    XCTAssertEqual(error.payload["code"], "unauthenticated")
    XCTAssertThrowsError(try c.receive(f.encoded(), on: old, now: h.now, time: h.timestamp(h.now)))
    XCTAssertNotNil(c.stream)
    h.revoke(c.id)
    XCTAssertThrowsError(try c.heartbeat(h))
    XCTAssertNil(c.stream)
    XCTAssertThrowsError(try c.connect(to: h))
  }

  func testSnapshotGapAtomicityDuplicatesAndLease() throws {
    let h = try SimHost()
    let c = try SimClient()
    try c.enroll(at: h)
    let camera = wireID()
    let stream = wireID()
    let snapshot = wireID()
    let base: [String: JSON] = [
      "streamId": .text(stream), "snapshotId": .text(snapshot), "totalPages": 1,
    ]
    let record: JSON = [
      "kind": "cameraState", "id": .text(camera), "switcherId": .text(wireID()), "inputId": "1",
      "state": "program", "reason": "freshSource",
    ]
    func deliver(_ kind: String, _ fields: [String: JSON]) throws {
      let bytes = try h.response(kind, .object(fields)).encoded()
      try c.receive(bytes, on: c.connection, now: h.now, time: h.timestamp(h.now))
    }
    try deliver("snapshot.begin", base)
    XCTAssertThrowsError(try deliver("snapshot.end", base))
    XCTAssertNil(c.stream)
    try deliver("snapshot.begin", base)
    var page = base
    page["index"] = 0
    page["records"] = .array([record])
    try deliver("snapshot.page", page)
    XCTAssertEqual(c.tally(camera), .unknown)
    try deliver("snapshot.end", base)
    XCTAssertEqual(c.tally(camera), .program)
    var delta: [String: JSON] = [
      "streamId": .text(stream), "prevSeq": 0, "seq": 1, "upserts": [], "deletes": [],
    ]
    try deliver("state.delta", delta)
    try deliver("state.delta", delta)
    XCTAssertEqual(c.tally(camera), .program)
    delta["seq"] = 3
    delta["prevSeq"] = 2
    XCTAssertThrowsError(try deliver("state.delta", delta))
    XCTAssertEqual(c.tally(camera), .unknown)
    try c.poll(h)  // First pull after a gap explicitly requests a fresh baseline.
    XCTAssertNotNil(c.stream)
    c.tick(3000)
    XCTAssertNil(c.stream)
    h.advance(3000)
    XCTAssertThrowsError(try h.poll(device: c.id, connection: c.connection))
  }

  func testCASScopedSequencesAndDowngrade() throws {
    let h = try SimHost()
    let director = try SimClient(mode: "director")
    let second = try SimClient(mode: "director")
    let op = try SimClient()
    for c in [director, second, op] { try c.enroll(at: h) }
    let preset = wireID()
    let p: JSON = [
      "kind": "preset", "resourceId": .text(preset), "expectedVersion": 0, "operation": "create",
      "fields": ["name": "cue", "text": "READY"],
    ]
    try director.request("resource.write", p, at: h)
    XCTAssertThrowsError(try second.request("resource.write", p, at: h))
    XCTAssertThrowsError(try op.request("resource.write", p, at: h))
    XCTAssertTrue(try op.poll(h).isEmpty)
    XCTAssertNil(op.records["preset/" + preset])
    let command = wireID()
    let update: JSON = [
      "kind": "preset", "resourceId": .text(preset), "expectedVersion": 1, "operation": "update",
      "fields": ["name": "cue", "text": "GO"],
    ]
    try director.request("resource.write", update, at: h, id: command)
    h.setRole(director.id, director: false)
    XCTAssertThrowsError(try director.request("resource.write", update, at: h, id: command))
    XCTAssertThrowsError(try director.connect(to: h))
    let narrowed = try SimClient(id: director.id, credential: director.credential)
    try narrowed.connect(to: h)
    XCTAssertNil(narrowed.records["preset/" + preset])
  }

  func testHealthyPeerCannotRefreshExpiredSource() throws {
    let h = try SimHost()
    let d = try SimClient(mode: "director")
    try d.enroll(at: h)
    let sid = wireID()
    let camera = wireID()
    for (kind, id, fields): (String, String, JSON) in [
      ("switcher", sid, ["name": "Mock", "profile": "sim"]),
      ("camera", camera, ["name": "Main", "source": ["switcherId": .text(sid), "inputId": "1"]]),
    ] {
      try d.request(
        "resource.write",
        [
          "kind": .text(kind), "resourceId": .text(id), "fields": fields,
          "expectedVersion": 0, "operation": "create",
        ], at: h)
    }
    var adapter = MockSwitcher()
    let generation = adapter.connect()
    adapter.observe(["1": Flags(true, true)], generation: generation, sequence: 1, at: 0)
    h.attach(adapter, id: sid)
    try d.poll(h)
    XCTAssertEqual(d.tally(camera), .program)
    for _ in 0..<2 {
      h.advance(1000)
      try d.heartbeat(h)
    }
    XCTAssertNotNil(d.stream)
    XCTAssertEqual(d.tally(camera), .unknown)
  }

  func testReconnectPolicy() {
    var retry = Reconnect()
    XCTAssertEqual(
      (0..<9).compactMap { _ in retry.delayMs(reason: "disconnected", sample: 1) },
      [500, 1000, 2000, 4000, 8000, 16000, 30000, 30000, 30000])
    XCTAssertNil(retry.delayMs(reason: "revoked", sample: 1))
    retry.healthy(for: 9999)
    XCTAssertEqual(retry.delayMs(reason: "resync", sample: 0.5), 15000)
    retry.healthy(for: 10000)
    XCTAssertEqual(retry.delayMs(reason: "disconnected", sample: 0.5), 250)
  }
}
