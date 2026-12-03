import Foundation
import TallyDomain
import TallyProtocol

private struct Staging {
  let stream: String
  let snapshot: String
  let count: Int
  var expires: Int
  var next = 0
  var records: [String: JSON] = [:]
  func accepts(_ p: JSON) -> Bool {
    stream == p["streamId"].string && snapshot == p["snapshotId"].string
      && count == p["totalPages"].int
  }
}

private struct ClientStore: Codable {
  var session: String?
  var host: String?
  var device: String?
  var assignedCamera: String?
  var inbox: [String: JSON] = [:]
  var receivedAt: [String: Int] = [:]
  var highest: [String: String] = [:]
  var pending: [String: String] = [:]
}

public typealias ClientError = TallyProtocol.SessionError
public final class OperatorClient {
  public let id: String
  public let credential: String
  public let mode: String
  public package(set) var connection = wireID()
  public private(set) var records: [String: JSON] = [:]
  private var store: ClientStore
  public var inbox: [String: JSON] { store.inbox }
  public private(set) var stream: String?
  private var staging: Staging?
  private var sequence = 0
  public package(set) var session: String?
  public package(set) var epoch: String?
  package var hostID: String?
  package var pongDeadline: Int?
  package var nonce: String?
  package let wire: Wire
  public init(
    mode: String = "operator", id: String = wireID(), credential: String = randomCredential(),
    checkpoint: Data? = nil
  ) throws {
    self.id = id
    self.mode = mode
    store =
      try checkpoint.map { try JSONDecoder().decode(ClientStore.self, from: $0) } ?? ClientStore()
    guard store.device == nil || store.device == id else { throw ClientError("wrongIdentity") }
    store.device = id
    hostID = store.host
    self.credential = credential
    wire = try Wire()
  }
  public func authenticate(host: String, response: Frame, now: Int) throws {
    guard response.type == "auth.ok", response.sender == host,
      response.payload["effectiveMode"].string == mode,
      let s = response.payload["sessionId"].string, let e = response.payload["epochId"].string,
      hostID == nil || hostID == host
    else { throw ClientError("Invalid host or role") }
    invalidate()
    hostID = host
    session = s
    epoch = e
    if store.session != s { store = ClientStore(session: s, host: host, device: id) }
    pongDeadline = now + 3000
  }
  public func pingNonce() -> String {
    if let nonce { return nonce }
    let value = wireID()
    nonce = value
    return value
  }
  package func discard(_ mid: String) { store.inbox[mid] = nil }
  public var pendingReceipts: [String: String] { store.pending }
  public func confirmed(_ mid: String, state: String) {
    if store.pending[mid] == state { store.pending[mid] = nil }
  }
  public var receiptStates: [String: String] { store.highest }
  public var latestMessages: [String] {
    store.inbox.keys.sorted { store.receivedAt[$0, default: 0] > store.receivedAt[$1, default: 0] }
  }
  public func checkpoint() throws -> Data { try JSONEncoder().encode(store) }
  public static func randomCredential() -> String {
    (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
  }

  package func clearProjection() {
    records = [:]
    staging = nil
    stream = nil
    sequence = 0
  }
  public func invalidate() {
    clearProjection()
    nonce = nil
    pongDeadline = nil
    session = nil
    epoch = nil
  }
  public func tick(_ now: Int) {
    for (mid, received) in store.receivedAt where now - received >= 7 * 86_400_000 {
      store.inbox[mid] = nil
      store.receivedAt[mid] = nil
    }
    if let staging, now >= staging.expires { clearProjection() }
    if let deadline = pongDeadline, now >= deadline { invalidate() }
  }
  public func tally(_ camera: String) -> Tally {
    guard stream != nil, let value = records["cameraState/" + camera]?["state"].string else {
      return .unknown
    }
    return Tally(rawValue: value) ?? .unknown
  }

  @discardableResult public func receive(
    _ data: Data, on incomingConnection: String, now: Int, time: String
  ) throws -> Frame {
    guard incomingConnection == connection else { throw ClientError("superseded") }
    do {
      tick(now)
      let f = try wire.decode(data, from: .server)
      try apply(f, now: now, time: time)
      return f
    } catch {
      clearProjection()
      throw error
    }
  }
  /// Queue an explicit UI action. Checkpointing preserves it across simulated app restarts.
  public func mark(_ message: String, seenOnly: Bool = false) throws {
    guard store.inbox[message] != nil else { throw ClientError("unknownMessage") }
    let next = store.highest[message] == "acknowledged" || !seenOnly ? "acknowledged" : "seen"
    store.highest[message] = next
    store.pending[message] = next
  }
  package func apply(_ f: Frame, now: Int, time: String) throws {
    guard session != nil, f.sender == hostID, f.session == session, f.epoch == epoch else {
      clearProjection()
      throw ClientError("staleEpoch")
    }
    let p = f.payload
    switch f.type {
    case "heartbeat.pong":
      if p["nonce"].string == nonce {
        pongDeadline = now + 3000
        nonce = nil
      }
    case "snapshot.begin":
      clearProjection()
      staging = Staging(
        stream: p["streamId"].string!, snapshot: p["snapshotId"].string!,
        count: p["totalPages"].int!, expires: now + 3000)
    case "snapshot.page":
      guard var stage = staging, stage.accepts(p), stage.next == p["index"].int,
        stage.next < stage.count
      else { throw ClientError("resync") }
      for item in p["records"].items {
        let key = item["kind"].string! + "/" + item["id"].string!
        guard stage.records.updateValue(item, forKey: key) == nil else {
          throw ClientError("resync")
        }
      }
      stage.next += 1
      stage.expires = now + 3000
      staging = stage
    case "snapshot.end":
      guard let stage = staging, stage.accepts(p), stage.next == stage.count else {
        throw ClientError("resync")
      }
      let currentCamera = stage.records["assignment/" + id]?["fields"]["cameraId"].string
      if store.assignedCamera != currentCamera {
        store.inbox = [:]
        store.receivedAt = [:]
      }
      store.assignedCamera = currentCamera
      records = stage.records
      stream = stage.stream
      staging = nil
    case "state.delta":
      guard let stream, p["streamId"].string == stream, p["seq"].int! == p["prevSeq"].int! + 1
      else { throw ClientError("resync") }
      if p["seq"].int! <= sequence { return }
      guard p["prevSeq"].int == sequence else { throw ClientError("resync") }
      for item in p["deletes"].items {
        records[item["kind"].string! + "/" + item["id"].string!] = nil
      }
      for item in p["upserts"].items {
        records[item["kind"].string! + "/" + item["id"].string!] = item
      }
      sequence += 1
    case "talk.offer":
      guard stream != nil else { throw ClientError("resync") }
      if let expires = p["expiresAt"].string, time >= expires { return }
      let mid = p["messageId"].string!
      if let old = store.inbox[mid], old != p { throw ClientError("conflict") }
      if store.highest[mid] == nil {
        store.inbox[mid] = p
        store.receivedAt[mid] = now
        store.highest[mid] = "delivered"
      }
      store.pending[mid] = store.highest[mid]
    case "command.result": break
    default: throw ClientError("invalid")
    }
  }
}
