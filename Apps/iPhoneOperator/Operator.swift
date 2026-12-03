#if os(iOS)
import AudioToolbox
#endif
import Foundation
import Network
import OperatorCore
import SwiftUI
import TallyProtocol

@MainActor final class Operator: ObservableObject {
  @Published var status = "Pair with a Director"
  @Published var detail = ""
  @Published private(set) var revision = 0
  @Published private(set) var incomingTalkbackID: String?
  private(set) var pairing: Pairing?
  private(set) var client: OperatorClient?
  @Published private(set) var mode = "operator"
  @Published private(set) var directorGrant = false
  @Published private(set) var supportsPhonePairing = false
  @Published private(set) var phoneInvitation: String?
  @Published private(set) var phoneInviteRequest: String?
  private var invitationTimer: Task<Void, Never>?

  func clearPhoneInvitation() {
    invitationTimer?.cancel()
    phoneInviteRequest = nil
    phoneInvitation = nil
  }

  func invitePhone() {
    guard directorReady, supportsPhonePairing, phoneInviteRequest == nil else { return }
    clearPhoneInvitation()
    let id = wireID()
    phoneInviteRequest = id
    detail = ""
    send("pair.invite", [:], id: id)
    invitationTimer = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(10)) } catch { return }
      guard self?.phoneInviteRequest == id else { return }
      self?.clearPhoneInvitation()
      self?.detail = "The Mac did not respond. Try creating another code."
    }
  }

  private var commands = Set<String>()
  var directorReady: Bool {
    phase == "live" && mode == "director" && directorGrant && client?.stream != nil
  }
  func chooseMode(_ next: String) {
    guard next != mode, next == "operator" || (next == "director" && directorGrant) else { return }
    clear()
    client = nil
    mode = next
    detail = ""
    halted = false
    attempt = 0
    connect()
  }
  func records(_ kind: String) -> [JSON] {
    guard directorReady, let client else { return [] }
    return client.records.values.filter { $0["kind"].string == kind }.sorted {
      ($0["id"].string ?? "") < ($1["id"].string ?? "")
    }
  }
  func command(_ type: String, _ payload: JSON) {
    guard directorReady, ["talk.send", "resource.write"].contains(type) else { return }
    let id = wireID()
    do {
      guard let wire, let c = client else { return }
      let f = Frame(
        type, sender: c.id, session: c.session, epoch: c.epoch, payload: payload, id: id,
        timestamp: utc)
      _ = try wire.decode(f.encoded(), from: .client)
      commands.insert(id)
      detail = "Awaiting Mac"
      send(type, payload, id: id)
    } catch { detail = "Check the fields and try again." }
  }
  private var socket: NWConnection?
  private var timer: Task<Void, Never>?
  private var retry: Task<Void, Never>?
  private var active = false, halted = false, attempt = 0
  private var request = "", phase = "", token = UUID()
  private var inflight = [String: (String, String)]()
  private var replies = [String: JSON]()
  private var replySession: String?
  private var outstanding = Set<String>()
  private var lastPing: (String, Int)?
  private(set) var latency: Int?
  private let wire: Wire?
  private let loadPair: () throws -> Pairing?
  private let savePair: (Pairing) throws -> Void
  private var secondLivePulse: Task<Void, Never>?
  private let tallyPulse: () -> Void
  private let alertTalkback: () -> Void
  private let directory: URL
  private let clockOrigin =
    Int(Date().timeIntervalSince1970 * 1000) - Int(ProcessInfo.processInfo.systemUptime * 1000)
  init(
    directory: URL = .applicationSupportDirectory,
    load: @escaping () throws -> Pairing? = { try Pairing.load() },
    save: @escaping (Pairing) throws -> Void = { try $0.save() },
    tallyPulse: @escaping @MainActor () -> Void = {
      #if os(iOS)
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
      #endif
    },
    alertTalkback: @escaping () -> Void = {
      #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .phone {
          AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        } else {
          UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
      #endif
    }
  ) {
    self.tallyPulse = tallyPulse
    self.alertTalkback = alertTalkback
    self.directory = directory
    loadPair = load
    savePair = save
    wire = try? Wire()
  }
  @Published private(set) var supportsRename = false
  var displayName: String {
    if let c = client, let name = c.records["device/" + c.id]?["name"].string { return name }
    return pairing?.displayName ?? ""
  }

  static func validName(_ input: String) -> Bool {
    let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    return (1...128).contains(name.unicodeScalars.count)
      && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  func rename(_ input: String) {
    guard phase == "live", supportsRename, Self.validName(input) else { return }
    let id = wireID()
    commands.insert(id)
    send("device.rename", ["name": .text(input.trimmingCharacters(in: .whitespacesAndNewlines))], id: id)
  }
  var camera: String? {
    guard let c = client else { return nil }
    return c.records["assignment/" + c.id]?["fields"]["cameraId"].string
  }
  var cameraFields: JSON { camera.flatMap { client?.records["camera/" + $0]?["fields"] } ?? .null }
  var tally: String { camera.flatMap { client?.tally($0).rawValue } ?? "unknown" }
  var messages: [String] {
    guard let c = client, c.stream != nil else { return [] }
    let time = utc
    return c.latestMessages.filter { (c.inbox[$0]?["expiresAt"].string ?? "") > time }
  }
  private var cache: URL {
    directory.appending(
      path: "Operator-" + (pairing?.device ?? "none") + (mode == "director" ? "-director" : "")
        + ".json")
  }
  private struct Cache: Codable {
    var client: Data
    var replies: [String: JSON]
    var session: String?
  }
  private func persist() throws {
    guard let client else { return }
    try FileManager.default.createDirectory(
      at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(
      Cache(client: try client.checkpoint(), replies: replies, session: replySession)
    ).write(to: cache, options: [.atomic, .completeFileProtection])
  }
  private var usesTabletModes: Bool {
    #if os(iOS)
      UIDevice.current.userInterfaceIdiom == .pad
    #else
      false
    #endif
  }

  func pair(_ text: String, route: String, name: String = "Camera operator") throws {
    guard Self.validName(name) else { throw ClientError("Enter a name of 1 to 128 characters.") }
    var next = try Pairing(invitation: text, route: route)
    next.displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    try savePair(next)
    clear()
    client = nil
    mode = usesTabletModes && next.preferredMode == "director" ? "director" : "operator"
    directorGrant = false
    pairing = next
    halted = false
    attempt = 0
    detail = ""
    connect()
  }
  func foreground(_ on: Bool) {
    active = on
    if on {
      do {
        let saved = try loadPair()
        if pairing == nil, usesTabletModes, saved?.preferredMode == "director" { mode = "director" }
        pairing = saved
        if pairing != nil && !halted && socket == nil { connect() }
      } catch { status = String(describing: error) }
    } else {
      clear()
      status = pairing == nil ? "Pair with a Director" : "Paused"
    }
  }
  func reconnect(route: String) throws {
    guard var p = pairing else { return }
    if !route.isEmpty {
      try p.selectRoute(route)
      try savePair(p)
      pairing = p
    }
    clear()
    halted = false
    attempt = 0
    connect()
  }
  private func clear() {
    secondLivePulse?.cancel()
    clearPhoneInvitation()
    supportsRename = false
    supportsPhonePairing = false
    commands.removeAll()
    directorGrant = false
    latency = nil
    lastPing = nil
    token = UUID()
    retry?.cancel()
    timer?.cancel()
    socket?.cancel()
    socket = nil
    client?.invalidate()
    inflight.removeAll()
    outstanding.removeAll()
    revision &+= 1
  }
  private func fail(_ reason: String, permanent: Bool = false) {
    clear()
    status = reason
    halted = permanent
    guard active, !permanent else { return }
    let delay = Int.random(in: 100...min(30_000, 500 << min(attempt, 6)))
    attempt += 1
    retry = Task {
      try? await Task.sleep(for: .milliseconds(delay))
      if !Task.isCancelled { connect() }
    }
  }
  private func connect() {
    guard active, let p = pairing else { return }
    clear()
    let generation = token
    do {
      if client == nil {
        let saved =
          FileManager.default.fileExists(atPath: cache.path)
          ? try JSONDecoder().decode(Cache.self, from: Data(contentsOf: cache)) : nil
        client = try OperatorClient(
          mode: mode, id: p.device, credential: p.credential, checkpoint: saved?.client)
        replies = saved?.replies ?? [:]
        replySession = saved?.session
      }
      let c = try p.socket { [weak self] in
        MainActor.assumeIsolated {
          guard self?.token == generation else { return }
          self?.fail("Director certificate rejected", permanent: true)
        }
      }
      socket = c
      status = "Connecting"
      phase = "connecting"
      c.stateUpdateHandler = { [weak self] state in
        MainActor.assumeIsolated {
          guard let self, self.token == generation else { return }
          switch state {
          case .ready:
            guard
              (c.metadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata)?.selectedSubprotocol == "tallycam.v1"
            else {
              self.fail("Incompatible Director", permanent: true)
              return
            }
            self.beginHandshake()
            self.receive(c, generation)
          case .failed, .waiting:
            if c.currentPath?.unsatisfiedReason == .localNetworkDenied {
              self.fail("Allow Local Network in Settings, then reconnect", permanent: true)
            } else {
              self.fail("Disconnected · retrying")
            }
          default: break
          }
        }
      }
      c.start(queue: .main)
      timer = Task {
        var ticks = 0
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          guard !Task.isCancelled, token == generation else { return }
          ticks += 1
          if phase == "live", let client {
            client.tick(clock)
            guard client.session != nil, client.stream != nil else {
              fail("Signal lost · reconnecting")
              return
            }
            let nonce = client.pingNonce()
            if lastPing?.0 != nonce { lastPing = (nonce, clock) }
            send("heartbeat.ping", ["nonce": .text(nonce)])
            if ticks >= 10 { attempt = 0 }
          } else if ticks > 8 {
            fail("Director timeout · retrying")
            return
          }
        }
      }
    } catch { fail(String(describing: error), permanent: true) }
  }
  private var clock: Int { clockOrigin + Int(ProcessInfo.processInfo.systemUptime * 1000) }
  private var utc: String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date())
  }
  private func beginHandshake() {
    guard let p = pairing, let invite = p.inviteId, let secret = p.inviteSecret else {
      authenticate()
      return
    }
    phase = "claim"
    status = "Pairing"
    request = send(
      "pair.claim",
      [
        "inviteId": .text(invite), "inviteSecret": .text(secret), "deviceName": .text(p.displayName ?? "Camera operator"),
        "credential": .text(p.credential),
      ])
  }
  private func authenticate() {
    guard let p = pairing else { return }
    phase = "auth"
    status = "Authenticating"
    request = send("auth.open", ["credential": .text(p.credential), "requestedMode": .text(mode)])
  }
  @discardableResult private func send(_ type: String, _ payload: JSON, id: String = wireID())
    -> String
  {
    guard let client, let socket else { return id }
    let frame = Frame(
      type, sender: client.id, session: client.session, epoch: client.epoch, payload: payload,
      id: id, timestamp: utc)
    let generation = token
    do {
      let bytes = try frame.encoded()
      socket.send(
        content: bytes,
        contentContext: .init(
          identifier: "tallycam.v1", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)]),
        isComplete: true,
        completion: .contentProcessed { [weak self] e in
          MainActor.assumeIsolated {
            if e != nil && self?.token == generation { self?.fail("Send interrupted · retrying") }
          }
        })
    } catch { fail(String(describing: error)) }
    return id
  }
  private func receive(_ c: NWConnection, _ generation: UUID) {
    c.receiveMessage { [weak self] bytes, ctx, _, error in
      MainActor.assumeIsolated {
        guard let self, self.token == generation else { return }
        guard error == nil, let bytes,
          (ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition)
            as? NWProtocolWebSocket.Metadata)?.opcode == .text
        else {
          self.fail("Connection lost · retrying")
          return
        }
        do {
          try self.handle(bytes)
          if self.token == generation { self.receive(c, generation) }
        } catch { self.fail("Resynchronising · " + String(describing: error)) }
      }
    }
  }
  private func handle(_ bytes: Data) throws {
    guard let wire, let c = client, var p = pairing else { throw ClientError("Missing pairing") }
    let f = try wire.decode(bytes, from: .server)
    let body = f.payload
    guard f.sender == p.hostId else { throw ClientError("Unexpected host") }
    let rid = body["requestId"].string ?? ""
    if f.type == "error" {
      let code = body["code"].string ?? "invalid"
      if phase == "auth", rid == request, code == "forbidden", mode == "director" {
        chooseMode("operator")
        detail = "This iPad has operator access. Change its role in Device Manager on the Mac to use Director mode."
        return
      }
      if phoneInviteRequest == rid {
        clearPhoneInvitation()
        detail = "Could not create a phone invitation · " + code
        return
      }
      if commands.remove(rid) != nil,
        !["unauthenticated", "revoked", "staleEpoch", "noSession"].contains(code)
      {
        detail =
          code == "conflict"
          ? "Another director changed this item. Reopen it before saving."
          : "Mac declined the command · " + code
        return
      }
      // A lost pair.accepted may leave a valid device credential on the Mac.
      if phase == "claim", rid == request, code == "unauthenticated" {
        authenticate()
        return
      }
      if phase == "live", ["forbidden", "expired", "invalid"].contains(code),
        inflight[rid] != nil || replies[rid] != nil
      {
        if let (mid, state) = inflight.removeValue(forKey: rid) { c.confirmed(mid, state: state) }
        replies[rid] = nil
        outstanding.remove(rid)
        try persist()
        detail = "Director declined the action · " + code
        return
      }
      fail(
        "Director · " + code,
        permanent: ["unauthenticated", "revoked", "forbidden", "unsupportedVersion"].contains(code))
      return
    }
    if phase == "claim", f.type == "pair.accepted", rid == request {
      authenticate()
      return
    }
    if phase == "auth", f.type == "auth.ok", rid == request {
      try c.authenticate(host: p.hostId, response: f, now: clock)
      supportsRename = body["features"].items.contains("device.rename")
      supportsPhonePairing = body["features"].items.contains("pair.invite")
      directorGrant = body["allowedModes"].items.contains("director")
      if replySession != c.session {
        replies = [:]
        replySession = c.session
      }
      // Old pairings predate saved mode selection. Use the authenticated Mac grant once.
      let restoreLegacyDirector = usesTabletModes && p.preferredMode == nil && directorGrant && mode == "operator"
      p.preferredMode = restoreLegacyDirector ? "director" : mode
      p.inviteId = nil
      p.inviteSecret = nil
      try savePair(p)
      pairing = p
      if restoreLegacyDirector {
        chooseMode("director")
        return
      }
      try persist()
      phase = "sync"
      status = "Synchronising"
      send("sync.request", [:])
      return
    }
    guard f.session == c.session, f.epoch == c.epoch, c.session != nil else {
      throw ClientError("Session changed")
    }
    if f.type == "pair.invitation" {
      guard directorReady, phoneInviteRequest == rid else { return }
      clearPhoneInvitation()
      let invitation: JSON = [
        "v": 1, "hostId": .text(p.hostId), "dnsName": .text(p.dnsName),
        "caSHA256": .text(p.caSHA256), "caDER": .text(p.caDER.base64EncodedString()),
        "port": .number(Int(p.port)), "addresses": .array(p.addresses.map(JSON.text)),
        "inviteId": body["inviteId"], "inviteSecret": body["inviteSecret"],
        "role": "operator", "expiresAt": body["expiresAt"],
      ]
      phoneInvitation = String(decoding: try JSONEncoder().encode(invitation), as: UTF8.self)
      invitationTimer = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(120)) } catch { return }
        self?.clearPhoneInvitation()
      }
      return
    }
    if f.type == "heartbeat.ping" {
      send("heartbeat.pong", body)
      return
    }
    let offeredID = f.type == "talk.offer" ? body["messageId"].string : nil
    let firstOffer = offeredID.map { c.receiptStates[$0] == nil } ?? false
    let previousCamera = camera
    let previousTally = tally
    _ = try c.receive(bytes, on: c.connection, now: clock, time: utc)
    if f.type == "heartbeat.pong", let lastPing, body["nonce"].string == lastPing.0 {
      latency = max(0, clock - lastPing.1)
      self.lastPing = nil
    }
    if f.type == "snapshot.begin" {
      phase = "sync"
      status = "Synchronising"
    }
    if ["snapshot.end", "state.delta"].contains(f.type),
       let confirmed = c.records["device/" + c.id]?["name"].string, confirmed != p.displayName {
      p.displayName = confirmed
      try savePair(p)
      pairing = p
    }
    if f.type == "snapshot.end" {
      phase = "live"
      status = "Connected"
      try persist()
    }
    if let offeredID {
      try persist()
      if active, firstOffer, c.receiptStates[offeredID] == "delivered" {
        incomingTalkbackID = offeredID
        alertTalkback()
      }
    }
    if f.type == "command.result" {
      if commands.remove(rid) != nil { detail = "Mac confirmed" }
      if let (mid, state) = inflight.removeValue(forKey: rid) { c.confirmed(mid, state: state) }
      if replies.removeValue(forKey: rid) != nil { detail = "Reply sent" }
      outstanding.remove(rid)
      try persist()
    }
    if mode == "operator", active, previousCamera != camera || previousTally != tally {
      secondLivePulse?.cancel()
      if phase == "live", tally == "preview" || tally == "program" {
        tallyPulse()
        if tally == "program" {
          secondLivePulse = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.tallyPulse()
          }
        }
      }
    }
    if phase == "live" { flush() }
    revision &+= 1
  }
  private func flush() {
    guard let c = client else { return }
    for (mid, state) in c.pendingReceipts where !inflight.values.contains(where: { $0.0 == mid }) {
      let id = wireID()
      inflight[id] = (mid, state)
      send("talk.receipt", ["messageId": .text(mid), "state": .text(state)], id: id)
    }
    for (id, payload) in replies where outstanding.insert(id).inserted {
      send("talk.reply", payload, id: id)
    }
  }
  func mark(_ id: String, seen: Bool) {
    do {
      try client?.mark(id, seenOnly: seen)
      try persist()
      flush()
      revision &+= 1
    } catch { fail("Could not save receipt", permanent: true) }
  }
  func reply(_ id: String, text: String) {
    guard !text.isEmpty, text.utf8.count <= 2048 else {
      detail = "Use 1–2048 bytes of text"
      return
    }
    replies[wireID()] = [
      "messageId": .text(wireID()), "parentMessageId": .text(id), "text": .text(text),
    ]
    do {
      try persist()
      detail = "Reply queued"
      flush()
    } catch { fail("Could not save reply", permanent: true) }
  }
}
