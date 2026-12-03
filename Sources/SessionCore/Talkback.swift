import TallyProtocol

extension SessionEngine {
  func parentForReply(_ f: Frame) throws -> Message {
    guard let parent = ledger.messages[f.payload["parentMessageId"].string!],
      parent.closed != true, let delivery = parent.recipients[f.sender], delivery.attempts > 0,
      delivery.state != "failed", routeValid(f.sender, delivery),
      ledger.grants[parent.sender]?.revoked == false,
      ledger.grants[parent.sender]?.role == "director"
    else { throw SessionError("forbidden") }
    return parent
  }
  func authorizeReceipt(_ f: Frame) throws -> Receipt {
    guard ledger.messages[f.payload["messageId"].string!]?.closed != true,
      let row = ledger.messages[f.payload["messageId"].string!]?.recipients[f.sender],
      row.attempts > 0, row.failure != "routeLost", routeValid(f.sender, row)
    else { throw SessionError("forbidden") }
    return row
  }
  func send(_ f: Frame) throws -> Int {
    let p = f.payload
    let id = p["messageId"].string!
    if let previous = ledger.messages[id] {
      guard previous.sender == f.sender, previous.type == f.type,
        previous.fingerprint == (try fingerprint(p))
      else { throw SessionError("conflict") }
      return previous.recipients.count
    }
    let body =
      p["text"].string ?? p["presetId"].string.flatMap { resource("preset", $0)?["text"].string }
    guard let body else { throw SessionError("invalid") }
    var audience: [String: Receipt] = [:]
    if f.type == "talk.reply" {
      let parent = try parentForReply(f)
      audience[parent.sender] = Receipt(camera: nil)
    } else {
      let target = p["target"]
      let kind = target["kind"].string!
      var cameras = Set(target["cameraIds"].items.compactMap(\.string))
      if kind == "group" {
        guard let group = resource("group", target["groupId"].string!) else {
          throw SessionError("invalid")
        }
        cameras = Set(group["cameraIds"].items.compactMap(\.string))
      }
      let devices = Set(target["deviceIds"].items.compactMap(\.string))
      for (device, grant) in ledger.grants where !grant.revoked {
        if kind == "devices", devices.contains(device) {
          audience[device] = Receipt(camera: nil)
        } else if kind != "devices", let camera = assigned(device),
          kind == "all" || cameras.contains(camera)
        {
          audience[device] = Receipt(camera: camera)
        }
      }
    }
    guard !audience.isEmpty else { throw SessionError("noRecipients") }
    let expires = now + 1_000 * (p["ttlSeconds"].int ?? 86_400)
    for device in audience.keys { audience[device]?.milestones["sent"] = now }
    ledger.messages[id] = Message(
      sender: f.sender, fingerprint: try fingerprint(p), parent: p["parentMessageId"],
      accepted: now, type: f.type, body: body, expires: expires, recipients: audience)
    return audience.count
  }
  private func routeValid(_ device: String, _ row: Receipt) -> Bool {
    ledger.grants[device]?.revoked == false && (row.camera == nil || assigned(device) == row.camera)
  }
  func invalidateRoutes() {
    for (mid, message) in ledger.messages {
      for (device, row) in message.recipients where row.state == "sent" {
        if !routeValid(device, row)
          || (message.type == "talk.reply" && ledger.grants[device]?.role != "director")
        {
          fail(mid, device, "routeLost")
        } else if now >= message.expires {
          fail(mid, device, "expired")
        } else if row.attempts == 5 && now >= row.nextAttempt {
          fail(mid, device, "retryExhausted")
        }
      }
    }
  }
  func purgeHistory() {
    // Keep ID/fingerprint tombstones through the simulated session.
    for (mid, message) in ledger.messages where now - message.accepted >= 7 * 86_400_000 {
      ledger.messages[mid]?.body = nil
    }
  }
  private func fail(_ mid: String, _ device: String, _ reason: String) {
    ledger.messages[mid]?.recipients[device]?.state = "failed"
    ledger.messages[mid]?.recipients[device]?.failure = reason
  }
  func offers(_ device: String) -> [Frame] {
    invalidateRoutes()
    var frames = [Frame]()
    for mid in ledger.messages.keys.sorted() {
      if frames.count == 8 { break }
      let message = ledger.messages[mid]!
      guard let body = message.body, var row = message.recipients[device], row.state == "sent",
        row.nextAttempt <= now
      else { continue }
      row.attempts += 1
      // Deterministic retry jitter derived from the recipient. No wall-clock sleeps.
      let window = 1000 << (row.attempts - 1)
      let offset = device.utf8.reduce(0) { ($0 * 31 + Int($1)) % 997 }
      row.nextAttempt = now + 1000 + window * offset / 997
      ledger.messages[mid]?.recipients[device] = row
      frames.append(
        response(
          "talk.offer",
          [
            "messageId": .text(mid), "senderId": .text(message.sender),
            "text": .text(body), "parentMessageId": message.parent,
            "expiresAt": .text(timestamp(message.expires)),
          ]))
    }
    return frames
  }
  func receipt(_ f: Frame) throws {
    let mid = f.payload["messageId"].string!
    let state = f.payload["state"].string!
    var row = try authorizeReceipt(f)
    let ranks = ["sent", "delivered", "seen", "acknowledged"]
    let rank = ranks.firstIndex(of: state)!
    if rank > (ranks.firstIndex(of: row.state) ?? 0) {
      row.state = state
      for milestone in ranks[1...rank] where row.milestones[milestone] == nil {
        row.milestones[milestone] = now
      }
      ledger.messages[mid]?.recipients[f.sender] = row
    }
  }
}
