import CryptoKit
import Foundation
import Network
import Security
import TallyProtocol

struct SmokeError: Error, CustomStringConvertible {
  let description: String
  init(_ s: String) { description = s }
}

/// All callbacks and mutable state are confined to queue. A separate main-thread
/// watchdog bounds the complete test, including a listener that never becomes ready.
final class Probe: @unchecked Sendable {
  let queue = DispatchQueue(label: "tallycam.loopback.probe")
  let done = DispatchSemaphore(value: 0)
  let wire: Wire
  let listener: NWListener
  let anchor: SecCertificate
  let name: String
  let pin: String
  let expectRejection: Bool
  let host = wireID(), session = wireID(), epoch = wireID(), nonce = wireID()
  var accepted: NWConnection?
  var client: NWConnection?
  var trustRejected = false
  private(set) var result: Result<Void, SmokeError>?

  @available(macOS 15.0, *)
  init(p12: URL, ca: URL, name: String, pin: String, reject: Bool) throws {
    wire = try Wire()
    self.name = name
    self.pin = pin
    expectRejection = reject
    guard let anchor = SecCertificateCreateWithData(nil, try Data(contentsOf: ca) as CFData) else {
      throw SmokeError("invalid anchor")
    }
    self.anchor = anchor
    var items: CFArray?
    let options: [String: Any] = [
      kSecImportToMemoryOnly as String: true, kSecImportExportPassphrase as String: "probe",
    ]
    guard
      SecPKCS12Import(try Data(contentsOf: p12) as CFData, options as CFDictionary, &items)
        == errSecSuccess,
      let item = (items as? [[String: Any]])?.first,
      let identity = item[kSecImportItemIdentity as String],
      let localIdentity = sec_identity_create(identity as! SecIdentity)
    else { throw SmokeError("identity import failed") }
    let tls = Self.tls()
    sec_protocol_options_set_local_identity(tls.securityProtocolOptions, localIdentity)
    let parameters = NWParameters(tls: tls)
    let ws = NWProtocolWebSocket.Options()
    ws.maximumMessageSize = 65_536
    ws.setClientRequestHandler(queue) { offered, _ in
      let matches = offered.contains("tallycam.v1")
      return .init(status: matches ? .accept : .reject, subprotocol: matches ? "tallycam.v1" : nil)
    }
    parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
  }
  static func tls() -> NWProtocolTLS.Options {
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
    return tls
  }
  func finish(_ result: Result<Void, SmokeError>) {
    guard self.result == nil else { return }
    self.result = result
    listener.cancel()
    client?.cancel()
    accepted?.cancel()
    done.signal()
  }
  func start() {
    listener.newConnectionHandler = { c in
      self.accepted = c
      c.start(queue: self.queue)
      c.receiveMessage { data, context, _, _ in
        guard !self.expectRejection else {
          if data != nil { self.finish(.failure(SmokeError("unexpected application bytes"))) }
          return
        }
        do {
          guard let data, Self.isText(context) else { throw SmokeError("expected text request") }
          let f = try self.wire.decode(data, from: .client)
          guard f.type == "heartbeat.ping" else { throw SmokeError("unexpected request") }
          let reply = Frame(
            "heartbeat.pong", sender: self.host, session: self.session, epoch: self.epoch,
            payload: f.payload, timestamp: f.timestamp)
          try self.send(reply, on: c)
        } catch { self.finish(.failure(SmokeError("server exchange: \(error)"))) }
      }
    }
    listener.stateUpdateHandler = { state in
      if case .ready = state, let port = self.listener.port { self.dial(port) }
      if case .failed(let e) = state { self.finish(.failure(SmokeError("listener: \(e)"))) }
    }
    listener.start(queue: queue)
  }
  static func isText(_ context: NWConnection.ContentContext?) -> Bool {
    (context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
      as? NWProtocolWebSocket.Metadata)?.opcode == .text
  }
  func send(_ f: Frame, on c: NWConnection) throws {
    let context = NWConnection.ContentContext(
      identifier: "tallycam.v1", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
    c.send(
      content: try f.encoded(), contentContext: context, isComplete: true,
      completion: .contentProcessed { e in
        if let e { self.finish(.failure(SmokeError("send: \(e)"))) }
      })
  }
  func dial(_ port: NWEndpoint.Port) {
    let tls = Self.tls()
    sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, name)
    sec_protocol_options_set_verify_block(
      tls.securityProtocolOptions,
      { _, reference, complete in
        let trust = sec_trust_copy_ref(reference).takeRetainedValue()
        let actual = SHA256.hash(data: SecCertificateCopyData(self.anchor) as Data).map {
          String(format: "%02x", $0)
        }.joined()
        let valid =
          actual == self.pin
          && SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, self.name as CFString))
            == errSecSuccess
          && SecTrustSetAnchorCertificates(trust, [self.anchor] as CFArray) == errSecSuccess
          && SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess
          && SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess
          && SecTrustEvaluateWithError(trust, nil)
        self.trustRejected = !valid
        complete(valid)
      }, queue)
    let p = NWParameters(tls: tls)
    let ws = NWProtocolWebSocket.Options()
    ws.maximumMessageSize = 65_536
    ws.setSubprotocols(["tallycam.v1"])
    p.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
    let c = NWConnection(to: .url(URL(string: "wss://127.0.0.1:\(port.rawValue)/v1")!), using: p)
    client = c
    c.stateUpdateHandler = { state in
      switch state {
      case .ready:
        do {
          let meta =
            c.metadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
          guard !self.expectRejection, meta?.selectedSubprotocol == "tallycam.v1" else {
            throw SmokeError("unexpected negotiation")
          }
          let ping = Frame(
            "heartbeat.ping", sender: wireID(), session: self.session, epoch: self.epoch,
            payload: ["nonce": .text(self.nonce)], timestamp: "2026-11-19T00:00:00.000Z")
          try self.send(ping, on: c)
          c.receiveMessage { data, context, _, _ in
            guard let data, Self.isText(context),
              let f = try? self.wire.decode(data, from: .server),
              f.type == "heartbeat.pong", f.sender == self.host, f.session == self.session,
              f.epoch == self.epoch, f.payload["nonce"] == .text(self.nonce)
            else {
              self.finish(.failure(SmokeError("unexpected pong")))
              return
            }
            self.finish(.success(()))
          }
        } catch { self.finish(.failure(SmokeError("\(error)"))) }
      case .failed(let e), .waiting(let e):
        if self.expectRejection && self.trustRejected {
          self.finish(.success(()))
        } else {
          self.finish(.failure(SmokeError("client: \(e)")))
        }
      default: break
      }
    }
    c.start(queue: queue)
  }
}

do {
  let args = CommandLine.arguments
  guard #available(macOS 15.0, *), args.count == 6, ["accept", "reject"].contains(args[5]) else {
    throw SmokeError(
      "usage on macOS 15+: wss-smoke identity.p12 anchor.der expected-name fingerprint accept|reject"
    )
  }
  let probe = try Probe(
    p12: URL(fileURLWithPath: args[1]), ca: URL(fileURLWithPath: args[2]), name: args[3],
    pin: args[4], reject: args[5] == "reject")
  probe.start()
  guard probe.done.wait(timeout: .now() + 12) == .success else { throw SmokeError("timeout") }
  try probe.result!.get()
  print("PASS loopback \(args[5])")
} catch {
  FileHandle.standardError.write(Data("\(error)\n".utf8))
  exit(1)
}
