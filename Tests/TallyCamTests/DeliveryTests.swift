@testable import SessionCore
import Foundation
import TallyDomain
import TallyProtocol
import XCTest

@testable import Simulation

final class DeliveryTests: XCTestCase {
  func testCheckpointAfterLostResponseAndLostReceipt() throws {
    let h = try SimHost()
    let d = try SimClient(mode: "director")
    let c = try SimClient()
    try d.enroll(at: h)
    try c.enroll(at: h)
    let mid = wireID()
    let request = wireID()
    let switcher = wireID()
    let camera = wireID()
    for (kind, rid, fields): (String, String, JSON) in [
      ("switcher", switcher, ["name": "Mock", "profile": "sim"]),
      (
        "camera", camera,
        ["name": "Cam", "source": ["switcherId": .text(switcher), "inputId": "1"]]
      ),
      ("assignment", c.id, ["cameraId": .text(camera)]),
    ] {
      try d.request(
        "resource.write",
        [
          "kind": .text(kind), "resourceId": .text(rid), "operation": "create",
          "expectedVersion": 0, "fields": fields,
        ], at: h)
    }
    var adapter = MockSwitcher()
    let gen = adapter.connect()
    adapter.observe(["1": Flags(true, false)], generation: gen, sequence: 1, at: 0)
    h.attach(adapter, id: switcher)
    let payload: JSON = ["messageId": .text(mid), "text": "STANDBY", "target": ["kind": "all"]]
    try d.request("talk.send", payload, at: h, id: request)
    let frames = try h.poll(device: c.id, connection: c.connection)
    for packet in frames { try c.receive(packet, on: c.connection, now: 0, time: h.timestamp(0)) }
    XCTAssertEqual(c.tally(camera), .program)
    try c.mark(mid)
    XCTAssertEqual(h.ledger.messages[mid]?.recipients[c.id]?.state, "sent")
    let recovered = try SimHost(checkpoint: h.checkpoint())
    XCTAssertEqual(recovered.id, h.id)
    XCTAssertEqual(recovered.session, h.session)
    XCTAssertNotEqual(recovered.epoch, h.epoch)
    let restored = try SimClient(id: c.id, credential: c.credential, checkpoint: c.checkpoint())
    try restored.connect(to: recovered)
    XCTAssertEqual(restored.tally(camera), .unknown)
    XCTAssertEqual(restored.inbox.count, 1)
    XCTAssertEqual(recovered.ledger.messages[mid]?.recipients[c.id]?.state, "acknowledged")
    try d.connect(to: recovered)
    let late = try SimClient()
    try late.enroll(at: recovered)
    try d.request(
      "resource.write",
      [
        "kind": "assignment", "resourceId": .text(late.id), "operation": "create",
        "expectedVersion": 0, "fields": ["cameraId": .text(camera)],
      ], at: recovered)
    try d.request("talk.send", payload, at: recovered, id: request)
    try d.request("talk.send", payload, at: recovered)  // New request ID, same immutable message.
    XCTAssertEqual(recovered.ledger.messages[mid]?.recipients.count, 1)
    var changed = payload.fields
    changed["text"] = "different"
    XCTAssertThrowsError(try d.request("talk.send", .object(changed), at: recovered, id: request))
    XCTAssertThrowsError(try d.request("talk.send", .object(changed), at: recovered))
    let old = Frame(
      "talk.send", sender: d.id, session: h.session, epoch: h.epoch, payload: payload, id: request,
      timestamp: h.timestamp(0))
    let stale = try Wire().decode(
      recovered.exchange(old.encoded(), connection: d.connection)[0], from: .server)
    XCTAssertEqual(stale.payload["code"], "staleEpoch")
    try restored.request(
      "talk.receipt", ["messageId": .text(mid), "state": "delivered"], at: recovered)
    XCTAssertEqual(recovered.ledger.messages[mid]?.recipients[c.id]?.state, "acknowledged")
  }

  func testExpiryRetryCeilingAndRetention() throws {
    let h = try SimHost()
    let d = try SimClient(mode: "director")
    let c = try SimClient()
    try d.enroll(at: h)
    try c.enroll(at: h)
    let mid = wireID()
    let expired = wireID()
    let target: JSON = ["kind": "devices", "deviceIds": [.text(c.id)]]
    try d.request(
      "talk.send", ["messageId": .text(expired), "text": "NOW", "target": target, "ttlSeconds": 1],
      at: h)
    let payload: JSON = ["messageId": .text(mid), "text": "sensitive body", "target": target]
    try d.request("talk.send", payload, at: h)
    h.advance(1000)
    for _ in 0..<5 {
      try c.connect(to: h)
      let batch = try h.poll(device: c.id, connection: c.connection)
      XCTAssertEqual(
        try batch.filter { try Wire().decode($0, from: .server).type == "talk.offer" }.count, 1)
      h.advance(20_000)
    }
    XCTAssertEqual(h.ledger.messages[expired]?.recipients[c.id]?.attempts, 0)
    XCTAssertEqual(h.ledger.messages[expired]?.recipients[c.id]?.failure, "expired")
    XCTAssertEqual(h.ledger.messages[mid]?.recipients[c.id]?.attempts, 5)
    XCTAssertEqual(h.ledger.messages[mid]?.recipients[c.id]?.failure, "retryExhausted")
    h.advance(7 * 86_400_000)
    try d.connect(to: h)
    try d.request("talk.send", payload, at: h)
    XCTAssertNil(h.ledger.messages[mid]?.body)
    XCTAssertFalse(String(decoding: try h.checkpoint(), as: UTF8.self).contains("sensitive body"))
    XCTAssertThrowsError(try SimHost(start: 0, checkpoint: h.checkpoint()))
  }

  func testRepliesReassignmentAndUnaddressedReceipts() throws {
    let h = try SimHost()
    let d = try SimClient(mode: "director")
    let c = try SimClient()
    let outsider = try SimClient()
    for client in [d, c, outsider] { try client.enroll(at: h) }
    let camera = wireID()
    let mid = wireID()
    let reply = wireID()
    try d.request(
      "resource.write",
      [
        "kind": "camera", "resourceId": .text(camera), "expectedVersion": 0, "operation": "create",
        "fields": ["name": "Comms", "source": nil],
      ], at: h)
    try d.request(
      "resource.write",
      [
        "kind": "assignment", "resourceId": .text(c.id), "expectedVersion": 0,
        "operation": "create",
        "fields": ["cameraId": .text(camera)],
      ], at: h)
    let target: JSON = ["kind": "cameras", "cameraIds": [.text(camera)]]
    try d.request(
      "talk.send", ["messageId": .text(mid), "target": target, "text": "READY?"], at: h)
    try c.poll(h)
    XCTAssertEqual(c.tally(camera), .messagingOnly)
    XCTAssertEqual(h.ledger.messages[mid]?.recipients[c.id]?.state, "delivered")
    try c.mark(mid, seenOnly: true)
    try c.flushReceipts(h)
    XCTAssertEqual(h.ledger.messages[mid]?.recipients[c.id]?.state, "seen")
    XCTAssertThrowsError(
      try outsider.request(
        "talk.receipt", ["messageId": .text(mid), "state": "acknowledged"], at: h))
    let response: JSON = [
      "parentMessageId": .text(mid), "messageId": .text(reply), "text": "Ready",
    ]
    XCTAssertThrowsError(try outsider.request("talk.reply", response, at: h))
    try c.request("talk.reply", response, at: h)
    try d.poll(h)
    XCTAssertEqual(d.inbox[reply]?["text"], "Ready")
    let pending = wireID()
    try d.request(
      "talk.send", ["messageId": .text(pending), "text": "MOVE", "target": target], at: h)
    try d.request(
      "resource.write",
      [
        "kind": "assignment", "resourceId": .text(c.id), "operation": "update",
        "expectedVersion": 1, "fields": ["cameraId": nil],
      ], at: h)
    try c.poll(h)
    XCTAssertEqual(h.ledger.messages[pending]?.recipients[c.id]?.failure, "routeLost")
    XCTAssertNil(c.inbox[mid])
    XCTAssertNil(c.inbox[pending])
    XCTAssertThrowsError(try c.request("talk.reply", response, at: h, id: wireID()))
  }
}
