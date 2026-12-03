import ATEMAdapter
import Foundation
import SwitcherAdapters
import VMixAdapter

struct Inventory: Encodable {
  struct Input: Encodable {
    let id: String
    let name: String
    let tally: String
  }
  let source: String
  let profile: String
  let scope: String
  let transport: String
  let phase: String
  let reason: String?
  let model: String?
  let build: String?
  let elapsedMs: Int?
  let inputs: [Input]
}

func printReport(
  _ sample: SwitcherSample?, source: String, capabilities: AdapterCapabilities, phase: String,
  reason: String?, elapsed: Int? = nil, state: AdapterState? = nil
) throws {
  let inputs =
    sample?.inputs.map { key, input in
      Inventory.Input(
        id: key, name: input.name,
        tally: state?.result(input: key, at: AdapterTime.milliseconds).0.rawValue
          ?? input.flags.tally.rawValue)
    }.sorted { $0.id < $1.id } ?? []
  let report = Inventory(
    source: source, profile: capabilities.profile, scope: capabilities.scope,
    transport: capabilities.transport,
    phase: phase, reason: reason, model: sample?.model, build: sample?.build, elapsedMs: elapsed,
    inputs: inputs)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  var line = try encoder.encode(report)
  line.append(10)
  try FileHandle.standardOutput.write(contentsOf: line)
}

private func fileReader(_ path: String) -> @Sendable () async throws -> Data {
  let file = URL(fileURLWithPath: path)
  return {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    return try handle.read(upToCount: 1_048_577) ?? Data()
  }
}

let usage = """
  Usage: tallycam-switcher replay XML [PROFILE.json] | inspect URL [PROFILE.json] | watch URL [PROFILE.json]
         tallycam-switcher atem-status | atem-replay JSON | atem-inspect IPv4 | atem-watch IPv4
  """
do {
  let args = CommandLine.arguments
  if Array(args.dropFirst()) == ["atem-status"] {
    guard ATEMAdapter.sdkAvailable else { throw AdapterFault.sdkUnavailable }
    print("ATEM SDK discovery factory available")
    exit(0)
  }
  let makeDriver: @Sendable () -> any SwitcherDriver
  switch (args.dropFirst().first, args.count) {
  case ("atem-replay", 3):
    let fetch = fileReader(args[2])
    makeDriver = { ATEMAdapter(fetch: fetch) }
  case ("atem-inspect", 3), ("atem-watch", 3):
    let address = try ATEMAddress(args[2])
    makeDriver = { ATEMAdapter(address: address) }
  case ("replay", 3...4), ("inspect", 3...4), ("watch", 3...4):
    let profile =
      try args.count == 4
      ? JSONDecoder().decode(
        VMixShowProfile.self, from: Data(contentsOf: URL(fileURLWithPath: args[3]))) : nil
    let driver: VMixAdapter
    if args[1] == "replay" {
      driver = VMixAdapter(profile: profile, fetch: fileReader(args[2]))
    } else {
      guard let url = URL(string: args[2]) else { throw AdapterFault.configuration }
      driver = try VMixAdapter(endpoint: url, profile: profile)
    }
    makeDriver = { driver }
  default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
  }
  let source = ["replay", "atem-replay"].contains(args[1]) ? "fixture" : "device"
  let connection = try SwitcherConnection(id: UUID(), makeDriver: makeDriver)
  if args[1] == "watch" || args[1] == "atem-watch" {
    for await state in await connection.connect() {
      try printReport(
        state.sample, source: source, capabilities: connection.capabilities,
        phase: state.phase.rawValue,
        reason: state.fault?.reason, state: state)
      if state.phase == .failed { exit(1) }
    }
  } else {
    let start = AdapterTime.milliseconds
    let sample = try await connection.testConnection()
    try printReport(
      sample, source: source, capabilities: connection.capabilities,
      phase: sample.restriction == nil ? "ready" : "restricted",
      reason: sample.restriction?.reason, elapsed: AdapterTime.milliseconds - start)
  }
} catch {
  let reason =
    (error as? AdapterFault)?.reason ?? "Could not read the requested file or configuration"
  FileHandle.standardError.write(Data((reason + "\n").utf8))
  exit(1)
}
