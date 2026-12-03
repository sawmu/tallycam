import Foundation
import Simulation

do {
  let arguments = CommandLine.arguments.dropFirst()
  let levels = try arguments.map {
    guard let n = Int($0), n >= 3 else {
      throw SimFailure(
        "usage: tallycam-sim [device-count ...] (one director and at least two operators)")
    }
    return n
  }
  print(
    "devices,samples,p50_ms,p95_ms,p99_ms,invalidate_fleet_ms,resync_fleet_ms,acknowledged,elapsed_ms"
  )
  for n in levels.isEmpty ? [8, 16, 32, 64] : levels {
    let r = try Trial.run(devices: n)
    print(
      String(
        format: "%d,%d,%.3f,%.3f,%.3f,%.3f,%.3f,%d,%.3f", n, r.samples.count,
        r.percentile(0.5), r.percentile(0.95), r.percentile(0.99), r.invalidationMs,
        r.resyncMs, r.receipts, r.elapsedMs))
  }
} catch {
  FileHandle.standardError.write(Data("simulation failed: \(error)\n".utf8))
  exit(1)
}
