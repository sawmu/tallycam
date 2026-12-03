import Foundation
import OperatorCore
import SessionCore
import TallyProtocol

public typealias SimClient = OperatorClient
extension OperatorClient {
  public func enroll(at host: SimHost) throws {
    let (invite, secret) = host.invite(director: mode == "director")
    let results = try request(
      "pair.claim",
      [
        "inviteId": .text(invite), "inviteSecret": .text(secret),
        "deviceName": .text(mode), "credential": .text(credential),
      ], at: host)
    guard results.first?.type == "pair.accepted" else { throw SimFailure("pairingFailed") }
    try connect(to: host)
  }
  public func connect(to host: SimHost) throws {
    tick(host.now)
    invalidate()
    connection = wireID()
    guard hostID == nil || hostID == host.id else { throw SimFailure("unexpectedHost") }
    hostID = host.id

    let reply = try request(
      "auth.open", ["credential": .text(credential), "requestedMode": .text(mode)], at: host)
    guard let auth = reply.first, auth.type == "auth.ok" else {
      throw SimFailure("unauthenticated")
    }
    try authenticate(host: host.id, response: auth, now: host.now)
    try sync(host)
    try flushReceipts(host)
  }
  public func sync(_ host: SimHost) throws {
    clearProjection()
    _ = try request("sync.request", [:], at: host)
  }
  public func heartbeat(_ host: SimHost) throws {
    tick(host.now)
    guard session != nil else { throw SimFailure("leaseExpired") }
    let value = wireID()
    nonce = value
    _ = try request("heartbeat.ping", ["nonce": .text(value)], at: host)
  }
  @discardableResult public func request(
    _ type: String, _ payload: JSON, at host: SimHost, id requestID: String = wireID()
  ) throws -> [Frame] {
    let pre = ["pair.claim", "auth.open"].contains(type)
    let frame = Frame(
      type, sender: id, session: pre ? nil : session, epoch: pre ? nil : epoch,
      payload: payload, id: requestID, timestamp: host.timestamp(host.now))
    return try host.exchange(frame.encoded(), connection: connection).map {
      let response = try wire.decode($0, from: .server)
      guard response.sender == host.id else { throw SimFailure("unexpectedHost") }
      if response.type == "error" {
        guard response.payload["requestId"].string == requestID else {
          throw SimFailure("uncorrelated")
        }
        let code = response.payload["code"].string!
        if ["unauthenticated", "staleEpoch", "revoked", "noSession"].contains(code) {
          invalidate()
        }
        throw SimFailure(code)
      }
      if pre || response.type == "command.result" {
        guard response.payload["requestId"].string == requestID else {
          throw SimFailure("uncorrelated")
        }
      }
      if !pre { try apply(response, now: host.now, time: host.timestamp(host.now)) }
      return response
    }
  }
  @discardableResult public func poll(_ host: SimHost) throws -> [Frame] {
    tick(host.now)
    guard session != nil else { throw SimFailure("leaseExpired") }
    do {
      if stream == nil { try sync(host) }
      let frames = try host.poll(device: id, connection: connection).map {
        try receive($0, on: connection, now: host.now, time: host.timestamp(host.now))
      }
      try flushReceipts(host)
      return frames
    } catch {
      clearProjection()
      throw error
    }
  }
  public func flushReceipts(_ host: SimHost) throws {
    for (mid, state) in pendingReceipts {
      do {
        try request("talk.receipt", ["messageId": .text(mid), "state": .text(state)], at: host)
      } catch let e as SimFailure where e.description == "forbidden" {
        discard(mid)
      }
      confirmed(mid, state: state)
    }
  }

}
