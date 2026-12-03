import Foundation
import TallyDomain
import TallyProtocol
import XCTest

func fixture(_ filename: String) throws -> Data {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
  return try Data(contentsOf: root.appendingPathComponent("protocol/v1/fixtures/" + filename))
}

final class ConformanceTests: XCTestCase {
  func testFrameCorpus() throws {
    let cases = try JSONDecoder().decode([JSON].self, from: fixture("frames.json"))
    let wire = try Wire()
    for item in cases {
      let bytes =
        try item["raw"].string.map { Data($0.utf8) } ?? JSONEncoder().encode(item["frame"])
      let origin = try XCTUnwrap(Origin(rawValue: item["origin"].string!))
      let result: String
      do {
        let decoded = try wire.decode(bytes, from: origin)
        XCTAssertEqual(try wire.decode(decoded.encoded(), from: origin), decoded)
        result = "accept"
      } catch let error as WireError { result = error.rawValue }
      XCTAssertEqual(result, item["expected"].string, item["name"].string!)
    }
    XCTAssertThrowsError(try wire.decode(Data(repeating: 32, count: 65_537), from: .client))
    XCTAssertThrowsError(try wire.decode(Data([0xff, 0xfe]), from: .client))
  }

  func testMockTranscript() throws {
    var adapter = MockSwitcher()
    let script = try JSONDecoder().decode([JSON].self, from: fixture("tally-transcript.json"))
    func flag(_ v: JSON) -> Bool? {
      if case .bool(let b) = v { return b }
      return nil
    }
    for step in script {
      switch step["op"] {
      case "connect": XCTAssertEqual(adapter.connect(), step["expectGeneration"].int)
      case "disconnect": adapter.disconnect()
      case "read":
        XCTAssertEqual(
          adapter.result(input: "1", at: step["now"].int!).0.rawValue, step["expect"].string)
      case "observe":
        let flags = Flags(
          flag(step["program"]), flag(step["preview"]),
          amberEnabled: flag(step["amberEnabled"]) ?? false,
          amber: flag(step["amber"]))
        adapter.observe(
          ["1": flags], generation: step["generation"].int!, sequence: step["sequence"].int!,
          at: step["now"].int!)
      default: XCTFail("Unknown test operation")
      }
    }
  }
}
