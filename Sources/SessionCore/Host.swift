import Foundation
import TallyDomain
import TallyProtocol

struct Binding {
  let device: String
  let mode: String
  let connection: String
  var peerDeadline: Int
  var stream: String?
  var sequence = 0
  var last: [String: JSON] = [:]
}
struct Invite {
  let issuer: String?
  let verifier: Data
  let role: String
  let until: Int
}

/// Single-writer session engine. The hosting owner supplies the clock and commits durable changes before sending replies.
public final class SessionEngine {
  let wire: Wire
  var ledger: Ledger
  var bindings: [String: Binding] = [:]
  private var invites: [String: Invite] = [:]
  // Failure-only budgets for the virtual peer address and the complete listener.
  private var failedAttempts: [String: Int] = [:]
  private var failures = 0
  private var windowStart = 0
  var adapters: [String: any SwitcherReading] = [:]
  public let epoch = wireID()
  public private(set) var now: Int
  public var id: String { ledger.host }
  public var session: String { ledger.session }
  private let timeOrigin: TimeInterval
  public init(start: Int? = nil, checkpoint: Data? = nil, timeOrigin: TimeInterval = 1_800_000_000)
    throws
  {
    self.timeOrigin = timeOrigin
    wire = try Wire()
    ledger = try checkpoint.map { try JSONDecoder().decode(Ledger.self, from: $0) } ?? Ledger()
    now = start ?? ledger.clockMs
    guard now >= ledger.clockMs else { throw SessionError("clockRollback") }
  }
  public func checkpoint() throws -> Data {
    ledger.clockMs = now
    return try JSONEncoder().encode(ledger)
  }
  public func advance(_ milliseconds: Int) {
    precondition(milliseconds >= 0)
    now += milliseconds
    bindings = bindings.filter { $0.value.peerDeadline > now }
    invalidateRoutes()
    purgeHistory()
  }
  public func setRole(_ device: String, director: Bool) {
    if !director { invites = invites.filter { $0.value.issuer != device } }
    ledger.grants[device]?.role = director ? "director" : "operator"
    disconnect(device)
    invalidateRoutes()
  }
  public func attach(_ adapter: any SwitcherReading, id: String) { adapters[id] = adapter }
  public func invite(director: Bool = false) -> (String, String) {
    issueInvitation(director: director, issuer: nil)
  }
  private func issueInvitation(director: Bool, issuer: String?) -> (String, String) {
    let id = wireID()
    let secret = randomSecret(bytes: 16)
    invites = invites.filter { $0.value.until > now && (issuer == nil || $0.value.issuer != issuer) }
    invites[id] = Invite(
      issuer: issuer, verifier: verifier(secret), role: director ? "director" : "operator", until: now + 120_000)
    return (id, secret)
  }
  package func resetConnections() {
    invites.removeAll()
    bindings = bindings.filter { $0.key == id }
    adapters.removeAll()
  }
  public func disconnect(_ device: String) { bindings.removeValue(forKey: device) }
  public func revoke(_ device: String) {
    invites = invites.filter { $0.value.issuer != device }
    ledger.grants[device]?.revoked = true
    disconnect(device)
    invalidateRoutes()
  }
  public func timestamp(_ ms: Int) -> String {
    let whole = Date(timeIntervalSince1970: timeOrigin + Double(ms / 1000)).ISO8601Format()
    return whole.dropLast() + String(format: ".%03dZ", ms % 1000)
  }

  func response(_ type: String, _ payload: JSON, scoped: Bool = true) -> Frame {
    Frame(
      type, sender: id, session: scoped ? session : nil, epoch: scoped ? epoch : nil,
      payload: payload, timestamp: timestamp(now))
  }
  public func exchange(_ bytes: Data, connection: String, endpoint: String? = nil) throws -> [Data]
  {
    let request = try wire.decode(bytes, from: .client)
    let address = endpoint ?? connection
    let preauth = ["pair.claim", "auth.open"].contains(request.type)
    if now - windowStart >= 60_000 {
      failedAttempts = [:]
      failures = 0
      windowStart = now
    }
    do {
      if preauth && (failures >= 256 || failedAttempts[address, default: 0] >= 8) {
        throw SessionError("rateLimited")
      }
      return try dispatch(request, connection: connection).map { try $0.encoded() }
    } catch let error as SessionError {
      if preauth && error.description == "unauthenticated" {
        failedAttempts[address, default: 0] += 1
        failures += 1
      }
      let retry = ["unavailable", "rateLimited"].contains(error.description)
      return [
        try response(
          "error",
          [
            "requestId": .text(request.id), "code": .text(error.description),
            "retryable": .bool(retry),
          ], scoped: request.session != nil && bindings[request.sender]?.connection == connection
        ).encoded()
      ]
    }
  }
  func dispatch(_ f: Frame, connection: String) throws -> [Frame] {
    let p = f.payload
    if f.type == "pair.claim" {
      guard let invitation = invites[p["inviteId"].string!], invitation.until > now,
        matchesSecret(p["inviteSecret"].string!, invitation.verifier),
        ledger.grants[f.sender] == nil,
        f.sender != id
      else { throw SessionError("unauthenticated") }
      ledger.grants[f.sender] = Grant(
        name: p["deviceName"].string!, verifier: verifier(p["credential"].string!),
        role: invitation.role)
      invites.removeValue(forKey: p["inviteId"].string!)
      return [
        response(
          "pair.accepted",
          ["requestId": .text(f.id), "hostId": .text(id), "role": .text(invitation.role)],
          scoped: false)
      ]
    }
    guard let grant = ledger.grants[f.sender], !grant.revoked else {
      throw SessionError("unauthenticated")
    }
    if f.type == "auth.open" {
      guard f.sender != id, matchesSecret(p["credential"].string!, grant.verifier) else {
        throw SessionError("unauthenticated")
      }
      let mode = p["requestedMode"].string!
      guard mode == "operator" || grant.role == "director" else { throw SessionError("forbidden") }
      bindings = bindings.filter { $0.value.connection != connection }
      bindings[f.sender] = Binding(
        device: f.sender, mode: mode, connection: connection, peerDeadline: now + 3000)
      let modes: JSON = grant.role == "director" ? ["director", "operator"] : ["operator"]
      return [
        response(
          "auth.ok",
          [
            "requestId": .text(f.id), "hostId": .text(id), "allowedModes": modes,
            "effectiveMode": .text(mode), "features": mode == "director" ? ["pair.invite", "device.rename"] : ["device.rename"], "sessionId": .text(session),
            "epochId": .text(epoch),
            "heartbeatMs": 1000, "leaseMs": 3000,
          ], scoped: false)
      ]
    }
    guard let binding = bindings[f.sender], binding.connection == connection else {
      throw SessionError("unauthenticated")
    }
    guard f.session == session else { throw SessionError("noSession") }
    guard f.epoch == epoch else { throw SessionError("staleEpoch") }
    switch f.type {
    case "heartbeat.ping":
      // Deliver fresh state before renewing the peer lease, even if a slow client only pings.
      let pending = try changes(for: binding)
      bindings[f.sender]?.peerDeadline = now + 3000
      return pending + [response("heartbeat.pong", p)]
    case "heartbeat.pong": return []
    case "pair.invite":
      guard binding.mode == "director", grant.role == "director" else { throw SessionError("forbidden") }
      let (key, secret) = issueInvitation(director: false, issuer: f.sender)
      return [response("pair.invitation", [
        "requestId": .text(f.id), "inviteId": .text(key), "inviteSecret": .text(secret),
        "expiresAt": .text(timestamp(now + 120_000)),
      ])]
    case "sync.request": return try snapshot(binding)
    default: break
    }
    if ["resource.write", "talk.send"].contains(f.type), binding.mode != "director" {
      throw SessionError("forbidden")
    }
    if f.type == "talk.reply" { _ = try parentForReply(f) }
    if f.type == "talk.receipt" { _ = try authorizeReceipt(f) }
    let key = f.sender + "/" + f.id
    if let old = ledger.mutations[key] {
      guard old.type == f.type, old.fingerprint == (try fingerprint(p)) else {
        throw SessionError("conflict")
      }
      return [response("command.result", old.result)]
    }
    var result: [String: JSON] = ["requestId": .text(f.id)]
    switch f.type {
    case "device.rename":
      let name = p["name"].string!.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      else { throw SessionError("invalid") }
      ledger.grants[f.sender]?.name = name
    case "resource.write": result["resourceVersion"] = .number(try write(p))
    case "talk.send", "talk.reply":
      result["recipientCount"] = .number(try send(f))
      result["messageId"] = p["messageId"]
    case "talk.receipt": try receipt(f)
    default: throw SessionError("invalid")
    }
    ledger.mutations[key] = Mutation(
      type: f.type, fingerprint: try fingerprint(p), result: .object(result))
    return [response("command.result", .object(result))]
  }

  func resource(_ kind: String, _ id: String) -> JSON? { ledger.resources[kind]?[id]?.fields }
  func assigned(_ device: String) -> String? { resource("assignment", device)?["cameraId"].string }

  private func write(_ p: JSON) throws -> Int {
    let kind = p["kind"].string!
    let id = p["resourceId"].string!
    let op = p["operation"].string!
    let old = ledger.resources[kind]?[id]
    let fields = p["fields"]
    guard p["expectedVersion"].int == (old?.version ?? 0),
      op == "create" ? old == nil : old?.fields != nil
    else { throw SessionError("conflict") }
    if op != "delete" {
      switch kind {
      case "camera":
        if let sid = fields["source"]["switcherId"].string, resource("switcher", sid) == nil {
          throw SessionError("invalid")
        }
      case "group":
        guard fields["cameraIds"].items.allSatisfy({ resource("camera", $0.string!) != nil }) else {
          throw SessionError("invalid")
        }
      case "assignment":
        guard ledger.grants[id]?.revoked == false else { throw SessionError("invalid") }
        if let cid = fields["cameraId"].string {
          guard resource("camera", cid) != nil else { throw SessionError("invalid") }
        }
      default: break
      }
    }
    let version = (old?.version ?? 0) + 1
    ledger.resources[kind, default: [:]][id] = Resource(
      version: version, fields: op == "delete" ? nil : fields)
    if kind == "switcher" && op == "delete" { adapters[id] = nil }
    if kind == "camera" && op == "delete" {
      for (device, assignment) in ledger.resources["assignment"] ?? [:]
      where assignment.fields?["cameraId"] == .text(id) {
        ledger.resources["assignment"]?[device] = Resource(
          version: assignment.version + 1, fields: ["cameraId": nil])
        bindings[device]?.stream = nil
      }
      for (group, item) in ledger.resources["group"] ?? [:] {
        guard var groupFields = item.fields?.fields, let ids = groupFields["cameraIds"]?.items,
          ids.contains(.text(id))
        else { continue }
        groupFields["cameraIds"] = .array(ids.filter { $0 != .text(id) })
        ledger.resources["group"]?[group] = Resource(
          version: item.version + 1, fields: .object(groupFields))
      }
    }
    if kind == "assignment" { bindings[id]?.stream = nil }
    invalidateRoutes()
    return version
  }
}
