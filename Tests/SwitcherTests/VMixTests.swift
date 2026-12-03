import Foundation
import Simulation
import SwitcherAdapters
import TallyProtocol
import VMixAdapter
import XCTest

private let cameraA = "00000000-0000-4000-8000-000000000001"
private let cameraB = "00000000-0000-4000-8000-000000000002"

private func fixture(_ name: String) throws -> Data {
  let url = try XCTUnwrap(
    Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
  return try Data(contentsOf: url)
}
private func profile() throws -> VMixShowProfile {
  try JSONDecoder().decode(VMixShowProfile.self, from: fixture("synthetic-profile.json"))
}

final class VMixTests: XCTestCase {
  func testInventoryCutAndReorderPreserveInputIdentity() throws {
    let profile = try profile()
    let first = try VMixXML.decode(fixture("main.xml"), profile: profile)
    let next = try VMixXML.decode(fixture("cut-reorder.xml"), profile: profile)
    XCTAssertNil(first.restriction)
    XCTAssertNil(next.restriction)
    XCTAssertEqual(first.inputs.count, 3)
    XCTAssertEqual(first.inputs[cameraA]?.flags.tally, .program)
    XCTAssertEqual(next.inputs[cameraA]?.flags.tally, .preview)
    XCTAssertEqual(next.inputs[cameraA]?.name, "A renamed")
    XCTAssertEqual(next.inputs[cameraB]?.flags.tally, .program)
    let xml = String(decoding: try fixture("main.xml"), as: UTF8.self)
    let both = xml.replacingOccurrences(of: "<preview>2", with: "<preview>1")
    XCTAssertEqual(
      try VMixXML.decode(Data(both.utf8), profile: profile).inputs[cameraA]?.flags.tally, .program)
  }

  func testIneligibleSamplesKeepInventoryAndInvalidateFlags() throws {
    let xml = String(decoding: try fixture("main.xml"), as: UTF8.self)
    let p = try profile()
    XCTAssertEqual(try VMixXML.decode(Data(xml.utf8)).restriction, .uncommissioned)
    let variants: [(String, String, AdapterFault)] = [
      ("28.0.0.999", "28.0.0.998", .unexpectedBuild),
      ("28.0.0.999", "29.0.0.999", .unexpectedBuild),
      ("False", "True", .fadeToBlack),
      ("number=\"2\"/>", "number=\"2\">1</overlay>", .activeOverlay),
      ("Capture", "VirtualSet", .unsupportedComposition),
      ("effect=\"Cut\"", "effect=\"Fade\"", .unsupportedComposition),
      ("Camera A</input>", "Camera A<overlay index=\"0\"/></input>", .unsupportedComposition),
      ("</vmix>", "<mix number=\"2\"><active>2</active></mix></vmix>", .unsupportedComposition),
      (cameraA, UUID().uuidString, .changedInventory),
      ("<overlay number=\"2\"/>", "", .changedInventory),
    ]
    for (from, to, reason) in variants {
      let sample = try VMixXML.decode(
        Data(xml.replacingOccurrences(of: from, with: to).utf8), profile: p)
      XCTAssertEqual(sample.restriction, reason)
      XCTAssertTrue(sample.inputs.values.allSatisfy { $0.flags.tally == .unknown })
    }
  }

  func testMalformedOrAmbiguousInventoryNeverBecomesBaseline() throws {
    let xml = String(decoding: try fixture("main.xml"), as: UTF8.self)
    let malformed = [
      (cameraA, cameraB), ("number=\"2\" type=", "number=\"1\" type="), ("<active>1", "<active>9"),
      ("<fadeToBlack>False</fadeToBlack>", ""), ("False", "maybe"),
      ("<active>1</active>", "<active>1</active><active>2</active>"),
      ("<overlay number=\"2\"/>", "<overlay number=\"1\"/>"), ("</inputs>", ""),
      ("<vmix>", "<!DOCTYPE vmix><vmix>"), ("<preview>2</preview>", "<preview><input/>2</preview>"),
    ]
    for (old, new) in malformed {
      XCTAssertThrowsError(
        try VMixXML.decode(
          Data(xml.replacingOccurrences(of: old, with: new).utf8), profile: profile()), old)
    }
    XCTAssertThrowsError(try VMixXML.decode(Data(repeating: 32, count: VMixXML.byteLimit + 1)))
  }

  func testEndpointsCannotCarryCommandsOrCredentials() throws {
    for endpoint in [
      "http://localhost/api/?Function=Cut", "http://a:b@localhost:8088/",
      "http://localhost/other", "file:///tmp/state", "http://localhost/api/#fragment",
    ] {
      XCTAssertThrowsError(try VMixAdapter(endpoint: XCTUnwrap(URL(string: endpoint))))
    }
  }

  @MainActor func testStageTwoOperatorUsesAdapterObservation() async throws {
    let p = try profile()
    let xml = try fixture("main.xml")
    let sid = UUID()
    let camera = wireID()
    let connection = try SwitcherConnection(id: sid) { VMixAdapter(profile: p) { xml } }
    var events = await connection.connect().makeAsyncIterator()
    var baseline = await events.next()
    if baseline?.phase == .connecting { baseline = await events.next() }
    let state = try XCTUnwrap(baseline)
    XCTAssertEqual(state.phase, .ready)
    let h = try SimHost(start: try XCTUnwrap(state.observedAt))
    let d = try SimClient(mode: "director")
    let c = try SimClient()
    try d.enroll(at: h)
    try c.enroll(at: h)
    let switcherID = sid.uuidString.lowercased()
    for (kind, id, fields): (String, String, JSON) in [
      ("switcher", switcherID, ["name": "Synthetic vMix", "profile": "vMix 28"]),
      (
        "camera", camera,
        ["name": "A", "source": ["switcherId": .text(switcherID), "inputId": .text(cameraA)]]
      ),
      ("assignment", c.id, ["cameraId": .text(camera)]),
    ] {
      try d.request(
        "resource.write",
        [
          "kind": .text(kind), "resourceId": .text(id), "fields": fields,
          "expectedVersion": 0, "operation": "create",
        ], at: h)
    }
    h.attach(state, id: switcherID)
    try c.poll(h)
    XCTAssertEqual(c.tally(camera), .program)
    h.advance(state.leaseMs)
    try c.poll(h)
    XCTAssertEqual(c.tally(camera), .unknown)
    await connection.disconnect()
  }
}
