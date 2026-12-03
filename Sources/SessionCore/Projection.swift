import Foundation
import TallyDomain
import TallyProtocol

extension SessionEngine {
  func projection(_ peer: Binding) -> [String: JSON] {
    var records = [String: JSON]()
    func put(_ kind: String, _ id: String, _ fields: [String: JSON]) {
      var record = fields
      record["kind"] = .text(kind)
      record["id"] = .text(id)
      records[kind + "/" + id] = .object(record)
    }
    let director = peer.mode == "director"
    let camera = assigned(peer.device)
    for (kind, entries) in ledger.resources {
      for (id, item) in entries {
        guard let fields = item.fields else { continue }
        guard
          director || (kind == "camera" && id == camera)
            || (kind == "assignment" && id == peer.device)
        else { continue }
        put(kind, id, ["version": .number(item.version), "fields": fields])
        if kind == "camera" {
          let source = fields["source"]
          let sid = source["switcherId"]
          let input = source["inputId"]
          let result: (Tally, String)
          if let switcher = sid.string, let inputID = input.string {
            result =
              adapters[switcher]?.result(input: inputID, at: now) ?? (
                .unknown, "switcherUnavailable"
              )
          } else {
            result = (.messagingOnly, "noSource")
          }
          put(
            "cameraState", id,
            [
              "switcherId": sid, "inputId": input, "state": .text(result.0.rawValue),
              "reason": .text(result.1),
            ])
        }
        if kind == "switcher" {
          let health = adapters[id]?.health(at: now) ?? (connected: false, reason: "disconnected")
          put(
            "switcherHealth", id,
            ["connected": .bool(health.connected), "reason": .text(health.reason)])
        }
      }
    }
    for (device, grant) in ledger.grants where !grant.revoked && (director || device == peer.device)
    {
      put(
        "device", device,
        [
          "name": .text(grant.name), "role": .text(grant.role),
          "online": .bool(bindings[device] != nil),
        ])
    }
    for (mid, message) in ledger.messages where director || message.sender == peer.device {
      for (device, row) in message.recipients {
        put(
          "delivery", row.id,
          [
            "messageId": .text(mid), "recipientId": .text(device), "state": .text(row.state),
            "failure": row.failure.map(JSON.text) ?? .null,
          ])
      }
    }
    return records
  }

  func snapshot(_ binding: Binding) throws -> [Frame] {
    invalidateRoutes()
    let stream = wireID()
    let token = wireID()
    let records = projection(binding)
    var pages = [[JSON]]()
    var page = [JSON]()
    var size = 0
    for key in records.keys.sorted() {
      let record = records[key]!
      let bytes = try JSONEncoder().encode(record).count + 1
      guard bytes <= 64_000 else { throw SessionError("unavailable") }
      if size + bytes > 64_000 {
        pages.append(page)
        page = []
        size = 0
      }
      page.append(record)
      size += bytes
    }
    if !page.isEmpty { pages.append(page) }
    let base: [String: JSON] = [
      "streamId": .text(stream), "snapshotId": .text(token), "totalPages": .number(pages.count),
    ]
    var frames = [response("snapshot.begin", .object(base))]
    for (index, records) in pages.enumerated() {
      var fields = base
      fields["index"] = .number(index)
      fields["records"] = .array(records)
      frames.append(response("snapshot.page", .object(fields)))
    }
    frames.append(response("snapshot.end", .object(base)))
    bindings[binding.device]?.stream = stream
    bindings[binding.device]?.sequence = 0
    bindings[binding.device]?.last = records
    return frames
  }

  /// Pull once on a bound simulator connection. An oversized diff is replaced by a
  /// new paged baseline. The harness never accumulates a per-device queue of old tally.
  public func poll(device: String, connection: String) throws -> [Data] {
    guard let b = bindings[device], b.connection == connection else {
      throw SessionError("unauthenticated")
    }
    let frames = try changes(for: b) + offers(device)
    return try frames.map { try $0.encoded() }
  }

  func changes(for binding: Binding) throws -> [Frame] {
    var b = binding
    invalidateRoutes()
    var frames: [Frame] = []
    if let stream = b.stream {
      let current = projection(b)
      let changes = current.keys.sorted().filter { b.last[$0] != current[$0] }.compactMap {
        current[$0]
      }
      let removed: [JSON] = b.last.keys.sorted().filter { current[$0] == nil }.map {
        ["kind": b.last[$0]!["kind"], "id": b.last[$0]!["id"]]
      }
      if !changes.isEmpty || !removed.isEmpty {
        let delta = response(
          "state.delta",
          [
            "streamId": .text(stream), "prevSeq": .number(b.sequence),
            "seq": .number(b.sequence + 1), "upserts": .array(changes), "deletes": .array(removed),
          ])
        if try delta.encoded().count > 65_536 {
          frames = try snapshot(b)
        } else {
          b.last = current
          b.sequence += 1
          bindings[b.device] = b
          frames = [delta]
        }
      }
    } else {
      frames = try snapshot(b)
    }
    return frames
  }
}
