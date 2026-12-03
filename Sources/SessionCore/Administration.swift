import Foundation
import TallyProtocol

extension SessionEngine {
  package func fields(_ kind: String,id: String) -> JSON? { resource(kind,id) }
  package var durableState: Ledger { ledger }
  package func prepareDirector(seed: Bool) throws {
    ledger.grants[id] = Grant(name: "Mac Director", verifier: Data(), role: "director")
    bindings[id] = Binding(device: id, mode: "director", connection: "local", peerDeadline: .max)
    if seed {
      for name in [
        "STANDBY", "GET READY", "GO LIVE", "HOLD SHOT", "WIDE SHOT", "CLOSE UP", "CHECK AUDIO",
        "CHANGE ANGLE", "RESET POSITION", "THANK YOU",
      ] {
        try local(
          "resource.write",
          [
            "kind": "preset", "resourceId": .text(wireID()), "expectedVersion": 0,
            "operation": "create", "fields": ["name": .text(name), "text": .text(name)],
          ])
      }
    }
  }
  @discardableResult package func local(_ type: String, _ payload: JSON) throws -> JSON {
    let frame = Frame(
      type, sender: id, session: session, epoch: epoch, payload: payload, timestamp: timestamp(now))
    let checked = try wire.decode(frame.encoded(), from: .client)
    return try dispatch(checked, connection: "local").first?.payload ?? .null
  }
  package var records: [JSON] {
    guard let local = bindings[id] else { return [] }
    return projection(local).values.sorted {
      ($0["fields"]["name"].string ?? $0["id"].string ?? "")
        < ($1["fields"]["name"].string ?? $1["id"].string ?? "")
    }
  }
  package var history: [JSON] {
    ledger.messages.sorted { $0.value.accepted > $1.value.accepted }.compactMap { key, msg in
      guard let body = msg.body else { return nil }
      return [
        "id": .text(key), "text": .text(body),
        "sender": .text(ledger.grants[msg.sender]?.name ?? msg.sender),
        "parent": msg.parent, "time": .text(timestamp(msg.accepted)),
      ]
    }
  }
  package func acceptLocalOffers() throws {
    for offer in offers(id) {
      try local("talk.receipt", ["messageId": offer.payload["messageId"], "state": "delivered"])
    }
  }
  package func device(on connection: String) -> String? {
    bindings.values.first { $0.connection == connection }?.device
  }
  package func renewPeer(on connection: String) {
    if let device = device(on: connection) { bindings[device]?.peerDeadline = now + 3000 }
  }
  package func forgetAdapter(_ key: String) { adapters[key] = nil }
  package func finishSession() {
    ledger.session = wireID()
    for (mid, message) in ledger.messages {
      ledger.messages[mid]?.closed = true
      for (device, row) in message.recipients where row.state == "sent" {
        ledger.messages[mid]?.recipients[device]?.state = "failed"
        ledger.messages[mid]?.recipients[device]?.failure = "sessionClosed"
      }
    }
    ledger.mutations.removeAll()
    resetConnections()
  }
}
