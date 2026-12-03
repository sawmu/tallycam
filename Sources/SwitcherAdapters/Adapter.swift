import Foundation
import TallyDomain

public struct AdapterCapabilities: Equatable, Sendable {
  public let profile: String
  public let scope: String
  public let transport: String
  public let program: Bool
  public let preview: Bool
  public init(profile: String, scope: String, transport: String, program: Bool, preview: Bool) {
    self.profile = profile
    self.scope = scope
    self.transport = transport
    self.program = program
    self.preview = preview
  }
}

public enum AdapterFault: Error, Equatable, Sendable {
  case sdkUnavailable, unsupportedModel, incompatibleFirmware, changingObservation
  case configuration, accessDenied, transport, timeout
  case http(Int)
  case oversized, invalidXML, invalidInventory
  case unexpectedBuild, uncommissioned, changedInventory, unsupportedComposition, fadeToBlack,
    activeOverlay
  case stale

  public var reason: String {
    switch self {
    case .changingObservation: "observationChangedDuringRead"
    case .sdkUnavailable: "atemSDKUnavailable"
    case .unsupportedModel: "unsupportedModel"
    case .incompatibleFirmware: "incompatibleFirmware"
    case .configuration: "invalidConfiguration"
    case .accessDenied: "accessDenied"
    case .transport: "transportUnavailable"
    case .timeout: "requestTimeout"
    case .http(let code): "http\(code)"
    case .oversized: "responseTooLarge"
    case .invalidXML: "invalidXML"
    case .invalidInventory: "ambiguousOrIncompleteInventory"
    case .unexpectedBuild: "unexpectedBuild"
    case .uncommissioned: "showNotCommissioned"
    case .changedInventory: "showInventoryChanged"
    case .unsupportedComposition: "unsupportedComposition"
    case .fadeToBlack: "fadeToBlackActive"
    case .activeOverlay: "overlayActive"
    case .stale: "sourceStale"
    }
  }
  public var retryable: Bool {
    switch self {
    case .transport, .timeout, .stale, .invalidXML, .invalidInventory: true
    case .http(let code): code == 408 || code == 429 || (500...599).contains(code)
    default: false
    }
  }
}

public struct ObservedInput: Sendable, Equatable {
  public let name: String
  public let flags: Flags
  public init(name: String, flags: Flags) {
    self.name = name
    self.flags = flags
  }
}

/// A complete inventory plus flags, sampled together. A restriction invalidates all
/// tally in this sample while leaving inventory available to the director.
public struct SwitcherSample: Sendable {
  public let build: String
  /// Local monotonic time immediately before obtaining fresh device evidence, if a
  /// driver had to establish a connection before it could start that observation.
  public let observationStartMs: Int?
  public let model: String?
  public let inputs: [String: ObservedInput]
  public let restriction: AdapterFault?
  public init(
    build: String, model: String? = nil, observationStartMs: Int? = nil,
    inputs: [String: ObservedInput],
    restriction: AdapterFault? = nil
  ) {
    self.observationStartMs = observationStartMs
    self.model = model
    self.build = build
    self.inputs = inputs
    self.restriction = restriction
  }
}

/// Drivers supply normalized baselines and support cancellation of an outstanding read.
/// The common connection owns their lifetime, retries, generation and observation lease.
public protocol SwitcherDriver: Sendable {
  var capabilities: AdapterCapabilities { get }
  func read() async throws -> SwitcherSample
}

public struct AdapterState: Sendable, SwitcherReading {
  public enum Phase: String, Sendable {
    case disconnected, connecting, ready, restricted, retrying, failed
  }
  public let switcherID: UUID
  public let generation: UUID
  public let sequence: Int
  public let phase: Phase
  public let sample: SwitcherSample?
  public let fault: AdapterFault?
  public let observedAt: Int?
  public let leaseMs: Int

  public func health(at now: Int) -> (connected: Bool, reason: String) {
    guard phase == .ready || phase == .restricted else {
      return (false, fault?.reason ?? phase.rawValue)
    }
    guard let observedAt, now >= observedAt, now - observedAt < leaseMs else {
      return (false, AdapterFault.stale.reason)
    }
    return (true, fault?.reason ?? phase.rawValue)
  }
  public func result(input: String, at now: Int) -> (Tally, String) {
    let status = health(at: now)
    guard status.connected, phase == .ready else { return (.unknown, status.reason) }
    guard let source = sample?.inputs[input] else { return (.unknown, "inputMissing") }
    return (source.flags.tally, source.flags.tally == .unknown ? "flagsUnavailable" : "freshSource")
  }
}

public struct MockDriver: SwitcherDriver {
  public let capabilities = AdapterCapabilities(
    profile: "mock", scope: "simulated input flags", transport: "in-process", program: true,
    preview: true)
  private let sample: @Sendable () async throws -> SwitcherSample
  public init(sample: @escaping @Sendable () async throws -> SwitcherSample) {
    self.sample = sample
  }
  public func read() async throws -> SwitcherSample { try await sample() }
}
