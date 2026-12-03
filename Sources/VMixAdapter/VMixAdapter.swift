import Foundation
import SwitcherAdapters

/// Supplied locally after checking the output routing and cuts-only operation for a show.
public struct VMixShowProfile: Codable, Sendable {
  public struct Transition: Codable, Equatable, Sendable {
    public let effect: String
    public let duration: Int
    public init(effect: String, duration: Int) {
      self.effect = effect
      self.duration = duration
    }
  }
  public let transitions: [Int: Transition]
  public let build: String
  public let inputKeys: Set<UUID>
  public let overlayCount: Int
  public init(
    build: String, inputKeys: Set<UUID>, overlayCount: Int, transitions: [Int: Transition]
  ) {
    self.transitions = transitions
    self.build = build
    self.inputKeys = inputKeys
    self.overlayCount = overlayCount
  }
}

public struct VMixAdapter: SwitcherDriver {
  public let capabilities = AdapterCapabilities(
    profile: "vMix 28", scope: "Main bus selection",
    transport: "HTTP XML (plaintext)", program: true, preview: true)
  private let profile: VMixShowProfile?
  private let fetch: @Sendable () async throws -> Data
  public init(profile: VMixShowProfile? = nil, fetch: @escaping @Sendable () async throws -> Data) {
    self.profile = profile
    self.fetch = fetch
  }
  public init(endpoint: URL, profile: VMixShowProfile? = nil) throws {
    let source = try VMixHTTP(endpoint: endpoint)
    self.init(profile: profile) { try await source.get() }
  }
  public func read() async throws -> SwitcherSample {
    try VMixXML.decode(await fetch(), profile: profile)
  }
}
