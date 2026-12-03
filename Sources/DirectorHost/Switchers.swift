import ATEMAdapter
import Foundation
import SessionCore
import SwitcherAdapters
import TallyDomain
import VMixAdapter

public struct SwitcherSettings: Codable, Equatable, Sendable {
  public var model: String
  public var endpoint: String
  public var profile: String
  public init(model: String, endpoint: String = "", profile: String = "") {
    self.model = model
    self.endpoint = endpoint
    self.profile = profile
  }
  private static let legacyATEM = "Blackmagic ATEM Mini Pro"
  public static let models = ["Blackmagic ATEM", "vMix 28", "Synthetic fixture"]

  public static func displayModel(_ model: String) -> String {
    model == legacyATEM ? models[0] : model
  }
  func connection(id: String) throws -> SwitcherConnection {
    guard let uuid = UUID(uuidString: id) else { throw SessionError("Invalid switcher ID") }
    switch Self.displayModel(model) {
    case Self.models[0]:
      let ip = try ATEMAddress(endpoint)
      return try SwitcherConnection(id: uuid) { ATEMAdapter(address: ip) }
    case Self.models[1]:
      guard let url = URL(string: endpoint) else {
        throw SessionError("Enter the vMix Web Controller URL")
      }
      let qualification =
        profile.isEmpty
        ? nil : try JSONDecoder().decode(VMixShowProfile.self, from: Data(profile.utf8))
      let driver = try VMixAdapter(endpoint: url, profile: qualification)
      return try SwitcherConnection(id: uuid) { driver }
    case Self.models[2]:
      return try SwitcherConnection(id: uuid) {
        MockDriver {
          let active = (AdapterTime.milliseconds / 4000) % 4
          var inputs = [String: ObservedInput]()
          for i in 0..<4 {
            inputs[String(i + 1)] = ObservedInput(
              name: "Input " + String(i + 1), flags: Flags(i == active, i == (active + 1) % 4))
          }
          return SwitcherSample(build: "Rotating four-input fixture", inputs: inputs)
        }
      }
    default: throw SessionError("Unknown switcher model")
    }
  }
}
struct LiveReading: SwitcherReading {
  let state: AdapterState
  func health(at now: Int) -> (connected: Bool, reason: String) {
    state.health(at: AdapterTime.milliseconds)
  }
  func result(input: String, at now: Int) -> (Tally, String) {
    state.result(input: input, at: AdapterTime.milliseconds)
  }
}
