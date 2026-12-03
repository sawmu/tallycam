import Foundation
import Network
import Security
import SessionCore
import TallyProtocol

@MainActor final class LANListener {
  final class Peer {
    let socket: NWConnection
    let address: String
    var device: String?
    var subscribed = false
    var queuedBytes = 0
    var lastHeartbeat: Int?
    var ping: (nonce: String, time: Int)?
    var latency: Int?
    let opened: Int
    init(_ c: NWConnection, time: Int) {
      socket = c
      opened = time
      if case .hostPort(let host, _) = c.endpoint {
        address = String(describing: host)
      } else {
        address = String(describing: c.endpoint)
      }
    }
  }
  let listener: NWListener
  weak var host: Director?
  var peers = [String: Peer]()
  init(identity: HostIdentity, port: UInt16, advertise: Bool, address: String, hostID: String)
    throws
  {
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
    sec_protocol_options_set_local_identity(tls.securityProtocolOptions, try identity.identity())
    let params = NWParameters(tls: tls)
    let ws = NWProtocolWebSocket.Options()
    ws.maximumMessageSize = 65_536
    ws.autoReplyPing = true
    ws.setClientRequestHandler(.main) { protocols, _ in
      let ok = protocols.contains("tallycam.v1")
      return .init(status: ok ? .accept : .reject, subprotocol: ok ? "tallycam.v1" : nil)
    }
    params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
    params.requiredLocalEndpoint = .hostPort(
      host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: port)!)
    listener = try NWListener(using: params)
    if advertise {
      listener.service = NWListener.Service(
        name: "TallyCam " + hostID.prefix(8), type: "_tallycam._tcp",
        txtRecord: NWTXTRecord(["major": "1", "hostId": hostID]))
    }
  }
  func start(_ owner: Director) {
    host = owner
    listener.stateUpdateHandler = { [weak self] state in
      MainActor.assumeIsolated {
        guard let self, self.host?.lan === self else { return }
        switch state {
        case .ready: self.host?.ready(port: self.listener.port?.rawValue ?? 0)
        case .failed(let error), .waiting(let error):
          self.host?.networkFailed(String(describing: error))
        default: break
        }
      }
    }
    listener.newConnectionHandler = { [weak self] c in
      MainActor.assumeIsolated {
        guard let self, let host = self.host, host.lan === self, self.peers.count < 128 else {
          c.cancel()
          return
        }
        let key = wireID()
        self.peers[key] = Peer(c, time: host.now)
        c.stateUpdateHandler = { [weak self] state in
          MainActor.assumeIsolated {
            switch state {
            case .failed, .cancelled: self?.close(key)
            default: break
            }
          }
        }
        c.start(queue: .main)
        self.receive(key)
      }
    }
    listener.start(queue: .main)
  }
  private func receive(_ key: String) {
    peers[key]?.socket.receiveMessage { [weak self] data, context, _, error in
      MainActor.assumeIsolated {
        guard let self, let host = self.host, let peer = self.peers[key] else { return }
        let opcode =
          (context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
          as? NWProtocolWebSocket.Metadata)?.opcode
        guard error == nil, opcode == .text, let data, data.count <= 65_536 else {
          self.close(key)
          return
        }
        do {
          let f = try host.wire.decode(data, from: .client)
          let replies = try host.exchange(data, request:f, key: key, address: peer.address)
          let device = host.engine.device(on: key)
          if device != peer.device {
            peer.subscribed = false
            peer.lastHeartbeat = nil
            peer.ping = nil
          }
          peer.device = device
          if device == f.sender && f.session == host.session && f.epoch == host.epoch {
            if f.type == "sync.request" { peer.subscribed = true }
            if f.type == "heartbeat.ping" { peer.lastHeartbeat = host.now }
            if f.type == "heartbeat.pong", let ping = peer.ping,
              f.payload["nonce"].string == ping.nonce
            {
              host.engine.renewPeer(on: key)
              peer.latency = host.now - ping.time
              peer.lastHeartbeat = host.now
              peer.ping = nil
            }
          }
          self.send(replies, to: key)
          self.prune()
          self.receive(key)
        } catch { self.close(key) }
      }
    }
  }
  func send(_ frames: [Data], to key: String) {
    guard let peer = peers[key] else { return }
    for bytes in frames {
      peer.queuedBytes += bytes.count
      guard peer.queuedBytes <= 2_097_152 else {
        close(key)
        return
      }
      let context = NWConnection.ContentContext(
        identifier: "tallycam.v1", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
      peer.socket.send(
        content: bytes, contentContext: context, isComplete: true,
        completion: .contentProcessed { [weak self] err in
          MainActor.assumeIsolated {
            if err != nil { self?.close(key) } else { self?.peers[key]?.queuedBytes -= bytes.count }
          }
        })
    }
  }
  func prune() {
    guard let host else { return }
    for (key, peer) in peers {
      if let device = peer.device {
        if host.engine.device(on: key) != device { close(key) }
      } else if host.now - peer.opened >= 10_000 {
        close(key)
      }
    }
  }
  func close(_ key: String) {
    guard let peer = peers.removeValue(forKey: key) else { return }
    if let device = host?.engine.device(on: key) { host?.engine.disconnect(device) }
    peer.socket.cancel()
  }
  func stop() {
    listener.cancel()
    for key in Array(peers.keys) { close(key) }
    host = nil
  }
}
