import ATEMAdapter
import Foundation
import SwitcherAdapters
import XCTest

@MainActor final class ATEMTests: XCTestCase {
  private func fixture() throws -> Data {
    let file = try XCTUnwrap(
      Bundle.module.url(
        forResource: "atem-mini-pro", withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: file)
  }

  func testNativeInputIDsAndTallyPrecedence() async throws {
    let data = try fixture()
    let sample = try await ATEMAdapter { data }.read()
    XCTAssertNil(sample.restriction)
    XCTAssertEqual(sample.model, "ATEM Mini Pro")
    XCTAssertEqual(sample.inputs["1"]?.flags.tally, .program)
    XCTAssertEqual(sample.inputs["2"]?.flags.tally, .preview)
    XCTAssertEqual(sample.inputs["3"]?.flags.tally, .standby)

    let renamed = Data(
      #"{"stable":true,"model":"ATEM Mini Pro","inputs":[{"id":"2","name":"Renamed","program":true,"preview":false},{"id":"1","name":"Wide","program":false,"preview":false}]}"#
        .utf8)
    let next = try await ATEMAdapter { renamed }.read()
    XCTAssertEqual(next.inputs["2"]?.name, "Renamed")
    XCTAssertEqual(next.inputs["2"]?.flags.tally, .program)
    XCTAssertEqual(next.inputs["1"]?.flags.tally, .standby)
    XCTAssertNil(next.inputs["3"])
  }

  func testChangingScanSuppressesTallyUntilStable() async throws {
    let data = try fixture()
    let changing = String(decoding: data, as: UTF8.self).replacingOccurrences(
      of: "\"stable\": true", with: "\"stable\": false")
    let sample = try await ATEMAdapter { Data(changing.utf8) }.read()
    XCTAssertEqual(sample.restriction, .changingObservation)
    XCTAssertTrue(sample.inputs.values.allSatisfy { $0.flags.tally == .unknown })
    let recovered = try await ATEMAdapter { data }.read()
    XCTAssertEqual(recovered.inputs["1"]?.flags.tally, .program)
  }

  func testATEMModelsUseTheSameSDKObservation() async throws {
    let original = String(decoding: try fixture(), as: UTF8.self)
    for model in ["ATEM Mini Pro ISO", "ATEM Television Studio HD8", "ATEM Constellation 8K"] {
      let bytes = Data(original.replacingOccurrences(of: "ATEM Mini Pro", with: model).utf8)
      let sample = try await ATEMAdapter { bytes }.read()
      XCTAssertEqual(sample.model, model)
      XCTAssertNil(sample.restriction)
      XCTAssertEqual(sample.inputs["1"]?.flags.tally, .program)
      XCTAssertEqual(sample.inputs["2"]?.flags.tally, .preview)
    }
  }

  func testUnavailableFlagsAffectOnlyTheInputWithoutEvidence() async throws {
    let original = String(decoding: try fixture(), as: UTF8.self)
    let bytes = Data(original.replacingOccurrences(of: #""program": false"#, with: #""program": null"#).utf8)
    let sample = try await ATEMAdapter { bytes }.read()
    XCTAssertEqual(sample.inputs["1"]?.flags.tally, .program)
    XCTAssertEqual(sample.inputs["2"]?.flags.tally, .unknown)
  }

  func testIncompleteOrAmbiguousObservationIsDiscarded() async throws {
    let original = String(decoding: try fixture(), as: UTF8.self)
    for (old, new) in [
      ("\"2\"", "\"1\""), ("\"1\"", "\"01\""), ("\"preview\": true", "\"preview\": 12"),
      ("\"Wide\"", "\"\""),
    ] {
      let bytes = Data(original.replacingOccurrences(of: old, with: new).utf8)
      do {
        _ = try await ATEMAdapter { bytes }.read()
        XCTFail("Unexpectedly accepted invalid observation")
      } catch let fault as AdapterFault { XCTAssertEqual(fault, .invalidInventory) }
    }
  }

  func testDeviceFreshnessAndDisconnectUseCommonLifecycle() async throws {
    let data = try fixture()
    let driver = ATEMAdapter { data }
    let connection = try SwitcherConnection(id: UUID()) { driver }
    var events = await connection.connect().makeAsyncIterator()
    var state = await events.next()
    if state?.phase == .connecting { state = await events.next() }
    let live = try XCTUnwrap(state)
    let start = try XCTUnwrap(live.observedAt)
    XCTAssertEqual(live.result(input: "1", at: start).0, .program)
    XCTAssertEqual(live.result(input: "1", at: start + live.leaseMs).0, .unknown)
    await connection.disconnect()
    let disconnected = await connection.state
    XCTAssertNil(disconnected.sample)
    XCTAssertEqual(disconnected.result(input: "1", at: start).0, .unknown)
  }

  func testAddressValidation() throws {
    XCTAssertNoThrow(try ATEMAddress("192.0.2.10"))
    for value in ["", "192.0.2.999", "http://192.0.2.10", "192.0.2.10\0suffix"] {
      XCTAssertThrowsError(try ATEMAddress(value))
    }
  }
}
