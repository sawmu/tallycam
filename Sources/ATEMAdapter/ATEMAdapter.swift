import CATEMBridge
import Darwin
import Foundation
import SwitcherAdapters
import TallyDomain

public struct ATEMAddress: Sendable {
  fileprivate let value: String
  public init(_ address: String) throws {
    var ip = in_addr()
    guard !address.utf8.contains(0), inet_pton(AF_INET, address, &ip) == 1 else {
      throw AdapterFault.configuration
    }
    value = address
  }
}

private typealias TimedRead = (data: Data, start: Int)

public struct ATEMAdapter: SwitcherDriver {
  public let capabilities = AdapterCapabilities(
    profile: "Blackmagic ATEM", scope: "Switcher-reported external input tally",
    transport: "Blackmagic Switchers SDK", program: true, preview: true)
  private let fetch: @Sendable () async throws -> TimedRead

  public static var sdkAvailable: Bool { TCATEMRuntimeAvailable() }

  public init(address: ATEMAddress) {
    let source = NativeSession(address: address.value)
    fetch = { try await source.read() }
  }

  public init(fetch: @escaping @Sendable () async throws -> Data) {
    self.fetch = {
      let start = AdapterTime.milliseconds
      return (try await fetch(), start)
    }
  }

  public func read() async throws -> SwitcherSample {
    let (bytes, start) = try await fetch()
    guard bytes.count <= 1_048_576 else { throw AdapterFault.oversized }
    struct Observation: Decodable {
      struct Input: Decodable {
        let id: String
        let name: String
        let program: Bool?
        let preview: Bool?
      }
      let model: String
      let stable: Bool
      let inputs: [Input]
    }
    guard let observation = try? JSONDecoder().decode(Observation.self, from: bytes),
      !observation.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !observation.inputs.isEmpty
    else { throw AdapterFault.invalidInventory }
    let restriction: AdapterFault? = observation.stable ? nil : .changingObservation
    var inputs = [String: ObservedInput]()
    for input in observation.inputs {
      guard let number = Int64(input.id), String(number) == input.id,
        !input.name.isEmpty, inputs[input.id] == nil
      else { throw AdapterFault.invalidInventory }
      inputs[input.id] = ObservedInput(
        name: input.name,
        flags: restriction == nil ? Flags(input.program, input.preview) : Flags(nil, nil))
    }
    return SwitcherSample(
      build: "unreported", model: observation.model, observationStartMs: start, inputs: inputs,
      restriction: restriction)
  }
}

/// The SDK's synchronous calls are serialized on a private queue. No SDK handle
/// crosses into the session coordinator or Swift's cooperative executor.
private final class NativeSession: @unchecked Sendable {
  let address: String
  private let queue = DispatchQueue(label: "TallyCam.ATEM.read")
  private var handle: OpaquePointer?
  init(address: String) { self.address = address }
  deinit { if let handle { TCATEMClose(handle) } }

  func read() async throws -> TimedRead {
    try Task.checkCancellation()
    let data: TimedRead = try await withCheckedThrowingContinuation { continuation in
      queue.async {
        var status = TCATEMOK
        if self.handle == nil { self.handle = TCATEMOpen(self.address as CFString, &status) }
        let start = AdapterTime.milliseconds
        if let handle = self.handle, let bytes = TCATEMCopySnapshot(handle, &status) {
          continuation.resume(returning: (bytes as Data, start))
          return
        }
        if let handle = self.handle {
          TCATEMClose(handle)
          self.handle = nil
        }
        let fault: AdapterFault
        switch status {
        case TCATEMUnavailable: fault = .sdkUnavailable
        case TCATEMIncompatible: fault = .incompatibleFirmware
        case TCATEMTimeout: fault = .timeout
        case TCATEMInventory: fault = .invalidInventory
        default: fault = .transport
        }
        continuation.resume(throwing: fault)
      }
    }
    try Task.checkCancellation()
    return data
  }
}
