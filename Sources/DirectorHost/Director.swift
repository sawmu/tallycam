import Combine
import Foundation
import Network
import SessionCore
import SwitcherAdapters
import TallyProtocol

@MainActor public final class Director: ObservableObject {
  public static var defaultDatabase: URL {
    URL.applicationSupportDirectory.appending(path: "TallyCam/director.sqlite3")
  }
  let store: SessionStore
  let wire: Wire
  let identityProvider: (String) throws -> HostIdentity
  var identity: HostIdentity?
  var engine: SessionEngine
  var lan: LANListener?
  private var settings: [String: SwitcherSettings]
  private var workers = [String: Task<Void, Never>]()
  private var generations = [String: UUID]()
  private var clockTask: Task<Void, Never>?
  private var lastTick = AdapterTime.milliseconds
  private var lastProbe = 0
  private var fatalStoreError: String?
  @Published public private(set) var recoverable: Bool
  @Published public private(set) var status = "Stopped"
  @Published public private(set) var port: UInt16 = 0
  @Published public private(set) var revision = 0
  @Published public private(set) var invitation: String?
  private var inviteDeadline = 0
  public private(set) var observations = [String: AdapterState]()
  public private(set) var address: String?
  public private(set) var preferredPort: UInt16
  public var running: Bool { lan != nil && port != 0 }
  public var busy: Bool { lan != nil }
  public var id: String { engine.id }
  public var session: String { engine.session }
  public var epoch: String { engine.epoch }
  public var now: Int { engine.now }
  public var history: [JSON] { engine.history }
  private var projection = [JSON]()
  public func rows(_ kind: String) -> [JSON] { projection.filter { $0["kind"].string == kind } }
  public func row(_ kind: String, _ id: String) -> JSON {
    rows(kind).first { $0["id"].string == id } ?? .null
  }
  public func config(_ id: String) -> SwitcherSettings? { settings[id] }
  public convenience init(database: URL) throws {
    try self.init(database: database, identity: HostIdentity.load)
  }
  init(database: URL, identity: @escaping (String) throws -> HostIdentity) throws {
    store = try SessionStore(url: database)
    let saved = try store.read()
    engine = try SessionEngine(
      start: Int(Date().timeIntervalSince1970 * 1000), checkpoint: saved?.ledger, timeOrigin: 0)
    settings = saved?.switchers ?? [:]
    recoverable = saved?.open ?? false
    address = saved?.address
    preferredPort = saved?.port ?? 9845
    identityProvider = identity
    wire = try Wire()
    try engine.prepareDirector(seed: saved == nil)
    let restored = engine.durableState
    engine.advance(0)
    if saved == nil || engine.durableState != restored { try persist() }
    refresh()
  }
  private func refresh(force: Bool = true) {
    let updated = engine.records
    if force || projection != updated {
      projection = updated
      revision &+= 1
    }
  }
  private func persist() throws {
    do {
      try store.save(
        StoredSession(
          ledger: try engine.checkpoint(), switchers: settings, address: address,
          port: preferredPort, open: recoverable))
    } catch {
      fatalStoreError = String(describing: error)
      shutdown()
      if let committed = try? store.read(),
        let restored = try? SessionEngine(start: now, checkpoint: committed.ledger, timeOrigin: 0)
      {
        engine = restored
        try? engine.prepareDirector(seed: false)
        settings = committed.switchers
        recoverable = committed.open
        address = committed.address
        preferredPort = committed.port ?? 9845
        refresh()
      }
      status = "Storage error. Reopen Director. " + String(describing: error)
      throw error
    }
  }
  private func transaction<T>(_ body: () throws -> T) throws -> T {
    if let fatalStoreError { throw SessionError(fatalStoreError) }
    let before = engine.durableState
    let previous = settings
    let result = try body()
    if before != engine.durableState || previous != settings { try persist() }
    return result
  }
  func exchange(_ data: Data, request: Frame, key: String, address: String) throws -> [Data] {
    try advance()
    let before = engine.durableState
    let switcherEdit = request.type == "resource.write" && request.payload["kind"] == "switcher"
    let frames = try transaction {
      let replies = try engine.exchange(data, connection:key, endpoint:address)
      if switcherEdit, let key = request.payload["resourceId"].string,
        settings[key] != nil, engine.fields("switcher",id:key)?["profile"].string != settings[key]?.model {
        settings[key] = nil
      }
      return replies
    }
    if switcherEdit { reconcileSwitchers() }
    if before != engine.durableState { refresh() }
    return frames
  }
  private func advance() throws {
    let current = AdapterTime.milliseconds
    try transaction { engine.advance(max(0, current - lastTick)) }
    lastTick = current
  }
  public func start(port: UInt16 = 9845, address selected: String? = nil, advertise: Bool = true)
    throws
  {
    guard lan == nil, fatalStoreError == nil else {
      throw SessionError(fatalStoreError ?? "Already hosting")
    }
    try advance()
    engine = try SessionEngine(start: now, checkpoint: engine.checkpoint(), timeOrigin: 0)
    try engine.prepareDirector(seed: false)
    let bind = advertise ? (selected ?? address ?? Self.addresses.first) : "127.0.0.1"
    guard let bind, !advertise || Self.addresses.contains(bind) else {
      throw SessionError("Choose an active local network address")
    }
    let cert = try identityProvider(id)
    let listener = try LANListener(
      identity: cert, port: port, advertise: advertise, address: bind, hostID: id)
    address = bind
    if port != 0 { preferredPort = port }
    identity = cert
    lan = listener
    status = "Starting"
    listener.start(self)
  }
  func ready(port: UInt16) {
    self.port = port
    recoverable = true
    do { try persist() } catch { return }
    status = "Hosting"
    reconcileSwitchers()
    refresh()
    clockTask = Task { [weak self] in
      while !Task.isCancelled {
        self?.tick()
        do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      }
    }
  }
  private func tick() {
    do {
      try advance()
      try transaction { try engine.acceptLocalOffers() }
      guard let lan else { return }
      lan.prune()
      let probe = now - lastProbe >= 1000
      for (key, peer) in lan.peers {
        guard let device = peer.device, peer.subscribed else { continue }
        let frames = try transaction { try engine.poll(device: device, connection: key) }
        lan.send(frames, to: key)
        if probe, peer.ping == nil || now - (peer.ping?.time ?? now) >= 3000 {
          let nonce = wireID()
          peer.ping = (nonce, now)
          let ping = Frame(
            "heartbeat.ping", sender: id, session: session, epoch: epoch,
            payload: ["nonce": .text(nonce)], timestamp: engine.timestamp(now))
          lan.send([try ping.encoded()], to: key)
        }
      }
      if probe { lastProbe = now }
      if invitation != nil && inviteDeadline <= now { invitation = nil }
      refresh(force: probe)
    } catch { if fatalStoreError == nil { networkFailed(String(describing: error)) } }
  }
  public func stop() throws {
    guard busy || recoverable else { return }
    try advance()
    shutdown()
    engine.finishSession()
    recoverable = false
    try persist()
    status = "Stopped"
    refresh()
  }
  private func shutdown() {
    clockTask?.cancel()
    clockTask = nil
    lan?.stop()
    lan = nil
    port = 0
    for task in workers.values { task.cancel() }
    workers.removeAll()
    generations.removeAll()
    observations.removeAll()
    invitation = nil
    identity = nil
    engine.resetConnections()
    refresh()
  }
  func networkFailed(_ reason: String) {
    shutdown()
    status = "Listener unavailable: " + reason
  }
  public func invite(director: Bool) throws {
    guard running, let identity else { throw SessionError("Start the session to pair devices") }
    try advance()
    let (key, secret) = engine.invite(director: director)
    let value: JSON = [
      "v": 1, "hostId": .text(id), "dnsName": .text(id + ".tallycam.invalid"),
      "caSHA256": .text(identity.pin), "caDER": .text(identity.ca.base64EncodedString()),
      "port": .number(Int(port)),
      "addresses": .array([address].compactMap { $0 }.map(JSON.text)), "inviteId": .text(key),
      "inviteSecret": .text(secret),
      "role": director ? "director" : "operator",
      "expiresAt": .text(engine.timestamp(now + 120_000)),
    ]
    invitation = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    inviteDeadline = now + 120_000
  }
  public func grant(_ device: String, director: Bool, revoke: Bool = false) throws {
    guard device != id else { throw SessionError("The host administers this session") }
    try transaction {
      if revoke { engine.revoke(device) } else { engine.setRole(device, director: director) }
    }
    lan?.prune()
    refresh()
  }
  public func write(
    _ kind: String, id resource: String, version: Int, fields: JSON?,
    config: SwitcherSettings? = nil
  ) throws {
    if let config { _ = try config.connection(id: resource) }
    var p: [String: JSON] = [
      "kind": .text(kind), "resourceId": .text(resource), "expectedVersion": .number(version),
      "operation": fields == nil ? "delete" : version == 0 ? "create" : "update",
    ]
    p["fields"] = fields
    try transaction {
      try engine.local("resource.write", .object(p))
      if kind == "switcher" { settings[resource] = config }
    }
    if kind == "switcher" {
      cancelSwitcher(resource)
      reconcileSwitchers()
    }
    refresh()
  }
  public var pairedDeviceIDs: [String] {
    rows("device").compactMap { $0["id"].string }.filter { $0 != id }.sorted()
  }
  public func pairedDeviceTarget() throws -> JSON {
    let devices = pairedDeviceIDs
    guard !devices.isEmpty else { throw SessionError("Pair a device before sending Talkback") }
    return ["kind": "devices", "deviceIds": .array(devices.map(JSON.text))]
  }
  @discardableResult public func send(target: JSON, text: String, preset: String? = nil, ttlSeconds: Int? = nil) throws -> Int {
    guard running else { throw SessionError("Start the session to send a message") }
    var p: [String: JSON] = ["messageId": .text(wireID()), "target": target]
    if let ttlSeconds { p["ttlSeconds"] = .number(ttlSeconds) }
    if let preset { p["presetId"] = .text(preset) } else { p["text"] = .text(text) }
    try advance()
    let result = try transaction { try engine.local("talk.send", .object(p)) }
    refresh()
    return result["recipientCount"].int ?? 0
  }
  public func mark(_ message: String, state: String) throws {
    _ = try transaction {
      try engine.local("talk.receipt", ["messageId": .text(message), "state": .text(state)])
    }
    refresh()
  }
  public func test(_ id: String, settings: SwitcherSettings) async throws -> SwitcherSample {
    try await settings.connection(id: id).testConnection()
  }
  private func cancelSwitcher(_ key: String) {
    workers.removeValue(forKey: key)?.cancel()
    generations[key] = nil
    observations[key] = nil
    engine.forgetAdapter(key)
  }
  private func reconcileSwitchers() {
    guard running else { return }
    let resources = engine.records.filter { $0["kind"] == "switcher" }
    let active = Set(
      resources.compactMap { r -> String? in
        guard let key = r["id"].string, settings[key]?.model == r["fields"]["profile"].string else {
          return nil
        }
        return key
      })
    for key in Array(workers.keys) where !active.contains(key) { cancelSwitcher(key) }
    for key in active where workers[key] == nil {
      guard let config = settings[key], let connection = try? config.connection(id: key) else {
        continue
      }
      let token = UUID()
      generations[key] = token
      workers[key] = Task { [weak self] in
        let stream = await connection.connect()
        for await state in stream {
          guard let self, self.generations[key] == token, !Task.isCancelled else { break }
          self.observations[key] = state
          self.engine.attach(LiveReading(state: state), id: key)
        }
        await connection.disconnect()
      }
    }
  }
  public func metrics(_ device: String) -> String {
    guard let peer = lan?.peers.values.first(where: { $0.device == device }) else {
      return "Offline"
    }
    let age =
      peer.lastHeartbeat.map { String(max(0, now - $0)) + " ms ago" } ?? "awaiting heartbeat"
    let rtt = peer.latency.map { String($0) + " ms RTT" } ?? "awaiting RTT"
    return peer.address + " · " + age + " · " + rtt
  }
  public static var addresses: [String] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return [] }
    defer { freeifaddrs(head) }
    var addresses = Set<String>()
    var next = head
    while let item = next {
      next = item.pointee.ifa_next
      guard let a = item.pointee.ifa_addr,
        [AF_INET, AF_INET6].contains(Int32(a.pointee.sa_family)),
        item.pointee.ifa_flags & UInt32(IFF_UP) != 0,
        item.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0
      else { continue }
      var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      if getnameinfo(
        a, socklen_t(a.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST)
        == 0
      {
        addresses.insert(
          String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
      }
    }
    return addresses.sorted()
  }
}
