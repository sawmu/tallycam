import Foundation
import TallyDomain
import TallyProtocol

public struct TrialResult {
  public let devices: Int
  public let samples: [Double]
  public let elapsedMs: Double
  public let invalidationMs: Double
  public let resyncMs: Double
  public let receipts: Int

  public func percentile(_ p: Double) -> Double {
    let sorted = samples.sorted()
    return sorted[max(0, Int(ceil(p * Double(sorted.count))) - 1)]
  }
}

public enum Trial {
  public static func run(devices: Int, transitions: Int = 24) throws -> TrialResult {
    guard devices >= 3, transitions > 0 else {
      throw SimFailure("need one director, two operators and a positive transition count")
    }
    let operatorCount = devices - 1
    func check(_ condition: Bool, _ reason: String) throws {
      if !condition { throw SimFailure(reason) }
    }
    func ms(since start: UInt64) -> Double {
      Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
    let start = DispatchTime.now().uptimeNanoseconds
    let host = try SimHost()
    let director = try SimClient(mode: "director")
    try director.enroll(at: host)
    func create(_ kind: String, _ id: String, _ fields: JSON) throws {
      try director.request(
        "resource.write",
        [
          "kind": .text(kind), "resourceId": .text(id), "operation": "create",
          "expectedVersion": 0, "fields": fields,
        ], at: host)
    }
    let a = wireID()
    let b = wireID()
    let camA = wireID()
    let camB = wireID()
    let group = wireID()
    for (sid, cid) in [(a, camA), (b, camB)] {
      try create("switcher", sid, ["name": "Mock", "profile": "simulated"])
      try create(
        "camera", cid, ["name": "Camera", "source": ["switcherId": .text(sid), "inputId": "1"]])
    }
    try create("group", group, ["name": "Floor", "cameraIds": [.text(camA), .text(camB)]])
    var clients = [SimClient]()
    for i in 0..<operatorCount {
      let client = try SimClient()
      try client.enroll(at: host)
      try create("assignment", client.id, ["cameraId": .text(i.isMultiple(of: 2) ? camA : camB)])
      clients.append(client)
    }
    var first = MockSwitcher()
    var second = MockSwitcher()
    let genA = first.connect()
    let genB = second.connect()
    second.observe(["1": Flags(false, true)], generation: genB, sequence: 1, at: host.now)
    host.attach(second, id: b)
    var samples = [Double]()
    for change in 1...transitions {
      let live = !change.isMultiple(of: 2)
      host.advance(10)
      let event = DispatchTime.now().uptimeNanoseconds
      first.observe(["1": Flags(live, true)], generation: genA, sequence: change, at: host.now)
      host.attach(first, id: a)
      for (i, client) in clients.enumerated() {
        try client.poll(host)
        if i.isMultiple(of: 2) {
          try check(client.tally(camA) == (live ? .program : .preview), "incorrect main tally")
          samples.append(ms(since: event))
        } else {
          try check(
            client.tally(camB) == .preview && client.tally(camA) == .unknown, "projection leak")
        }
      }
    }
    let loss = DispatchTime.now().uptimeNanoseconds
    first.disconnect()
    host.attach(first, id: a)
    for (i, client) in clients.enumerated() {
      try client.poll(host)
      try check(
        i.isMultiple(of: 2) ? client.tally(camA) == .unknown : client.tally(camB) == .preview,
        "invalidation")
    }
    let invalidation = ms(since: loss)
    let last = clients[operatorCount - 1]
    host.disconnect(last.id)
    last.invalidate()
    let mid = wireID()
    let command = wireID()
    let payload: JSON = [
      "messageId": .text(mid), "target": ["kind": "group", "groupId": .text(group)],
      "text": "HOLD SHOT",
    ]
    for _ in 0..<2 { try director.request("talk.send", payload, at: host, id: command) }
    let reconnect = DispatchTime.now().uptimeNanoseconds
    // Stagger recovery with reproducible full-jitter samples on the virtual clock.
    let restartOrder = clients.enumerated().map { index, client in
      var retry = Reconnect()
      let sample = Double((index * 137 + 53) % 997) / 997
      return (retry.delayMs(reason: "disconnected", sample: sample)!, client)
    }.sorted { $0.0 < $1.0 }
    var previousDelay = 0
    for (delay, client) in restartOrder {
      host.advance(delay - previousDelay)
      previousDelay = delay
      try client.connect(to: host)
      try client.heartbeat(host)
    }
    let resync = ms(since: reconnect)
    for client in clients {
      try client.poll(host)
      try check(client.inbox.count == 1 && client.inbox[mid]?["text"] == "HOLD SHOT", "delivery")
      try client.mark(mid)
      try client.flushReceipts(host)
    }
    try director.poll(host)
    let receipts = director.records.values.filter {
      $0["kind"] == "delivery" && $0["state"] == "acknowledged"
    }.count
    try check(receipts == operatorCount, "missing per-device receipt")
    try director.request(
      "resource.write",
      [
        "kind": "assignment", "resourceId": .text(clients[0].id),
        "operation": "update", "expectedVersion": 1, "fields": ["cameraId": .text(camB)],
      ], at: host)
    try clients[0].poll(host)
    try check(
      clients[0].tally(camB) == .preview && clients[0].tally(camA) == .unknown, "reassignment")
    return TrialResult(
      devices: devices, samples: samples, elapsedMs: ms(since: start),
      invalidationMs: invalidation, resyncMs: resync, receipts: receipts)
  }
}
