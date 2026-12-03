import AppKit
import Foundation
import TallyProtocol
import Vision
import XCTest

@testable import DirectorHost
@testable import OperatorTransport

final class OperatorTests: XCTestCase {
  @MainActor func testDirectorTabletPairsPhoneFromDisplayedQR() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: dir) }
    let host = try Director(database: dir.appendingPathComponent("host.sqlite"),
                            identity: { try HostIdentity.issue(host: $0) })
    func waitFor(_ message: String, _ ready: () -> Bool) async throws {
      for _ in 0..<150 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(60))
      }
      throw NSError(domain: message, code: 1)
    }
    try host.start(port: 0, advertise: false)
    defer { try? host.stop() }
    try await waitFor("Host ready") { host.running }
    var tabletPair: Pairing?
    let tablet = Operator(directory: dir, load: { tabletPair }, save: { tabletPair = $0 })
    tablet.foreground(true)
    defer { tablet.foreground(false) }
    try host.invite(director: true)
    try tablet.pair(XCTUnwrap(host.invitation), route: "127.0.0.1")
    try await waitFor("Director grant") { tablet.directorGrant && tablet.status == "Connected" }
    tablet.chooseMode("director")
    try await waitFor("Director ready") { tablet.directorReady }
    tablet.invitePhone()
    try await waitFor("Invitation received") { tablet.phoneInvitation != nil }
    let image = try XCTUnwrap(InvitationQR.image(XCTUnwrap(tablet.phoneInvitation)))
    let scan = VNDetectBarcodesRequest()
    scan.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image).perform([scan])
    let scanned = try XCTUnwrap(scan.results?.first?.payloadStringValue)
    var phonePair: Pairing?
    let phone = Operator(directory: dir, load: { phonePair }, save: { phonePair = $0 })
    phone.foreground(true)
    defer { phone.foreground(false) }
    try phone.pair(scanned, route: "")
    try await waitFor("Operator connected") { phone.status == "Connected" }
    XCTAssertEqual(phonePair?.hostId, host.id)
    XCTAssertNotEqual(phonePair?.device, tabletPair?.device)
    XCTAssertFalse(phone.directorGrant)
    phone.invitePhone()
    XCTAssertNil(phone.phoneInviteRequest)
    var reused: Pairing?
    let other = Operator(directory: dir, load: { reused }, save: { reused = $0 })
    other.foreground(true)
    defer { other.foreground(false) }
    try other.pair(scanned, route: "")
    try await waitFor("Consumed invitation rejected") { other.status.contains("unauthenticated") }
  }

  @MainActor func testBroadcastToAssignedAndUnassignedOperators() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: dir) }
    let host = try Director(database: dir.appendingPathComponent("test.sqlite"),
                            identity: { try HostIdentity.issue(host: $0) })
    func waitFor(_ description: String, _ predicate: () -> Bool) async throws {
      for _ in 0..<150 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(60))
      }
      throw NSError(domain: description, code: 1)
    }
    try host.start(port: 0, advertise: false)
    defer { try? host.stop() }
    try await waitFor("Listener ready") { host.running }
    XCTAssertThrowsError(try host.pairedDeviceTarget())
    let camera = wireID()
    try host.write("camera", id: camera, version: 0, fields: ["name": "Studio", "source": nil])
    var clients = [Operator]()
    defer { clients.forEach { $0.foreground(false) } }
    for index in 0..<3 {
      let directory = dir.appendingPathComponent("operator-\(index)")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var pairing: Pairing?
      let client = Operator(directory: directory, load: { pairing }, save: { pairing = $0 })
      clients.append(client)
      client.foreground(true)
      try host.invite(director: false)
      try client.pair(try XCTUnwrap(host.invitation), route: "127.0.0.1")
      try await waitFor("Operator connected") { client.status == "Connected" }
      if index < 2 {
        try host.write("assignment", id: try XCTUnwrap(pairing?.device), version: 0,
                       fields: ["cameraId": .text(camera)])
      }
    }
    XCTAssertEqual(try host.send(target: ["kind": "all"], text: "Camera cue"), 2)
    try await waitFor("Both devices assigned to one camera received the cue") {
      clients[0].messages.count == 1 && clients[1].messages.count == 1
    }
    XCTAssertTrue(clients[2].messages.isEmpty)
    XCTAssertEqual(try host.send(target: host.pairedDeviceTarget(), text: "Crew cue"), 3)
    let mid = try XCTUnwrap(host.history.first { $0["text"] == "Crew cue" }?["id"].string)
    try await waitFor("Every paired operator received the same broadcast") {
      clients.allSatisfy { $0.messages.contains(mid) }
    }
    for client in clients { client.mark(mid, seen: false) }
    try await waitFor("Three independent acknowledgements") {
      host.rows("delivery").filter { $0["messageId"].string == mid && $0["state"] == "acknowledged" }.count == 3
    }
  }

  @MainActor func testOperatorLifecycleAgainstDirector() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = try Director(
      database: folder.appendingPathComponent("session.sqlite"),
      identity: { try HostIdentity.issue(host: $0) })
    let sid = wireID()
    let camera = wireID()
    let config = SwitcherSettings(model: "Synthetic fixture")
    try host.write(
      "switcher", id: sid, version: 0,
      fields: ["name": "Rehearsal", "profile": .text(config.model)], config: config)
    try host.write(
      "camera", id: camera, version: 0,
      fields: ["name": "Studio", "source": ["switcherId": .text(sid), "inputId": "1"]])
    func wait(_ description: String, _ condition: () -> Bool) async throws {
      for _ in 0..<150 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(60))
      }
      throw NSError(domain: description, code: 1)
    }
    try host.start(port: 0, advertise: false)
    defer { try? host.stop() }
    try await wait("Host ready") { host.running }
    try host.invite(director: false)
    var saved: Pairing?
    let phone = Operator(directory: folder, load: { saved }, save: { saved = $0 })
    phone.foreground(true)
    defer { phone.foreground(false) }
    try phone.pair(try XCTUnwrap(host.invitation), route: "127.0.0.1", name: "  Ana  ")
    try await wait("Paired and synced") { phone.status == "Connected" }
    let device = try XCTUnwrap(saved?.device)
    XCTAssertEqual(host.row("device", device)["name"], "Ana")
    XCTAssertTrue(phone.supportsRename)
    phone.rename("  李 Mei  ")
    try await wait("Updated crew name") {
      host.row("device", device)["name"] == "李 Mei" && saved?.displayName == "李 Mei"
    }
    try host.write("assignment", id: device, version: 0, fields: ["cameraId": .text(camera)])
    try await wait("Fresh tally") {
      phone.camera == camera && ["program", "preview", "standby"].contains(phone.tally)
    }
    try host.send(target: ["kind": "all"], text: "Hold shot")
    try await wait("Talkback received") { phone.messages.count == 1 }
    let mid = try XCTUnwrap(phone.messages.first)
    phone.mark(mid, seen: false)
    phone.reply(mid, text: "Holding")
    try await wait("Acknowledgement and reply") {
      host.rows("delivery").contains {
        $0["messageId"].string == mid && $0["state"] == "acknowledged"
      } && host.history.contains { $0["text"] == "Holding" }
    }
    phone.foreground(false)
    XCTAssertEqual(phone.tally, "unknown")
    let resumed = Operator(directory: folder, load: { saved }, save: { saved = $0 })
    resumed.foreground(true)
    defer { resumed.foreground(false) }
    try await wait("Restored inbox and camera") {
      resumed.camera == camera && resumed.messages == [mid]
    }
    XCTAssertEqual(resumed.displayName, "李 Mei")
    try host.grant(device, director: false, revoke: true)
    try await wait("Revocation") {
      resumed.status.contains("unauthenticated") && resumed.tally == "unknown"
    }
  }
}

extension OperatorTests {
  @MainActor func testPairedIPhoneSimulator() async throws {
    guard let device = ProcessInfo.processInfo.environment["TALLYCAM_STAGE5_SIMULATOR"],
      UUID(uuidString: device) != nil
    else { throw XCTSkip("Set TALLYCAM_STAGE5_SIMULATOR to an installed iPhone simulator UUID") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: dir) }
    let database = dir.appendingPathComponent("trial.sqlite")
    var host = try Director(
      database: database,
      identity: { try HostIdentity.issue(host: $0) })
    let camera = wireID()
    let sid = wireID()
    let settings = SwitcherSettings(model: "Synthetic fixture")
    try host.write(
      "switcher", id: sid, version: 0,
      fields: ["name": "Fixture", "profile": .text(settings.model)], config: settings)
    try host.write(
      "camera", id: camera, version: 0,
      fields: ["name": "Camera 1", "source": ["switcherId": .text(sid), "inputId": "1"]])
    try host.start(port: 0, advertise: false)
    defer { try? host.stop() }
    for _ in 0..<100 where !host.running { try await Task.sleep(for: .milliseconds(50)) }
    let tablet = ProcessInfo.processInfo.environment["TALLYCAM_STAGE6_TABLET"] == "1"
    try host.invite(director: tablet)
    let proxy = Process()
    proxy.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    proxy.arguments = [
      try XCTUnwrap(
        Bundle.module.url(forResource: "link", withExtension: "py", subdirectory: "Fixtures")
      ).path, dir.path, String(host.port),
    ]
    try proxy.run()
    defer {
      if proxy.isRunning {
        proxy.terminate()
        proxy.waitUntilExit()
      }
    }
    let portFile = dir.appendingPathComponent("port")
    for _ in 0..<50 where !FileManager.default.fileExists(atPath: portFile.path) {
      try await Task.sleep(for: .milliseconds(40))
    }
    let proxyPort = try XCTUnwrap(Int(String(contentsOf: portFile, encoding: .utf8)))
    var fields = try JSONDecoder().decode(JSON.self, from: Data(XCTUnwrap(host.invitation).utf8))
      .fields
    fields["port"] = .number(proxyPort)
    let invite = String(decoding: try JSONEncoder().encode(JSON.object(fields)), as: UTF8.self)
    let image = try XCTUnwrap(InvitationQR.image(invite))
    let file = dir.appendingPathComponent("invitation.png")
    try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      .write(to: file)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
    child.currentDirectoryURL = root
    child.arguments = [
      "-project", "TallyCam.xcodeproj", "-scheme", "TallyCam Operator", "-derivedDataPath",
      ".build/iphone", "-destination", "id=" + device, "-parallel-testing-enabled", "NO",
      "-only-testing:OperatorLiveTests/OperatorLiveTests/testLiveDirector", "test",
    ]
    child.environment = ProcessInfo.processInfo.environment.merging([
      "TEST_RUNNER_TALLYCAM_TRIAL_FILE": file.path
    ]) { _, new in new }
    let log = root.appendingPathComponent(".build/iphone-simulator-trial.log")
    FileManager.default.createFile(atPath: log.path, contents: nil)
    let output = try FileHandle(forWritingTo: log)
    defer { try? output.close() }
    child.standardOutput = output
    child.standardError = output
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    var assigned = false
    var downgraded = false
    var restarted = false
    for _ in 0..<1200 where child.isRunning {
      if !assigned, !tablet || FileManager.default.fileExists(atPath: dir.appendingPathComponent("operator-ready").path),
        let peer = host.rows("device").first(where: { $0["id"].string != host.id }),
        let id = peer["id"].string
      {
        try host.write("assignment", id: id, version: 0, fields: ["cameraId": .text(camera)])
        try host.send(target: ["kind": "all"], text: "Stand by camera one")
        assigned = true
      }
      if !restarted,
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("restart").path)
      {
        let originalSession = host.session
        let originalEpoch = host.epoch
        let identity = try XCTUnwrap(host.identity)
        let port = host.port
        try host.send(target: ["kind": "all"], text: "Cue across restart")
        host.networkFailed("Fixture interruption")
        host = try Director(database: database, identity: { _ in identity })
        XCTAssertTrue(host.recoverable)
        XCTAssertEqual(host.session, originalSession)
        XCTAssertNotEqual(host.epoch, originalEpoch)
        XCTAssertEqual(host.row("cameraState", camera)["state"], "unknown")
        try host.start(port: port, advertise: false)
        for _ in 0..<100 where !host.running { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(host.running, host.status)
        try Data().write(to: dir.appendingPathComponent("resumed"))
        restarted = true
      }
      if tablet, !downgraded,
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("downgrade").path),
        let peer = host.rows("device").first(where: { $0["id"].string != host.id }),
        let id = peer["id"].string
      {
        try host.grant(id, director: false)
        downgraded = true
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTAssertFalse(child.isRunning)
    if !child.isRunning { XCTAssertEqual(child.terminationStatus, 0) }
    XCTAssertTrue(assigned)
    XCTAssertTrue(restarted)
    let restoredCue = try XCTUnwrap(host.history.first { $0["text"] == "Cue across restart" })
    let deliveries = host.rows("delivery").filter { $0["messageId"] == restoredCue["id"] }
    XCTAssertEqual(deliveries.count, 1)
    XCTAssertEqual(deliveries.first?["state"], "acknowledged")
    if tablet {
      XCTAssertTrue(downgraded)
      XCTAssertTrue(host.history.contains { $0["text"] == "Tablet cue" })
    }
    XCTAssertTrue(host.history.contains { $0["text"] == "Ready on camera" })
    XCTAssertTrue(host.rows("delivery").contains { $0["state"] == "acknowledged" })
  }
}

extension OperatorTests {
  @MainActor func testMixedAppleSession() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let phone = env["TALLYCAM_STAGE5_SIMULATOR"], let pad = env["TALLYCAM_STAGE6_SIMULATOR"],
      phone != pad,
      [phone, pad].allSatisfy({ UUID(uuidString: $0) != nil })
    else { throw XCTSkip("Requires iPhone and iPad simulator UUIDs") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: dir) }
    let host = try Director(
      database: dir.appendingPathComponent("session.sqlite"),
      identity: { try HostIdentity.issue(host: $0) })
    let source = wireID()
    let config = SwitcherSettings(model: "Synthetic fixture")
    try host.write(
      "switcher", id: source, version: 0,
      fields: ["name": "Fixture", "profile": .text(config.model)], config: config)
    try host.write(
      "camera", id: wireID(), version: 0,
      fields: ["name": "Camera 1", "source": ["switcherId": .text(source), "inputId": "1"]])
    try host.start(port: 0, advertise: false)
    defer { try? host.stop() }
    for _ in 0..<100 where !host.running { try await Task.sleep(for: .milliseconds(50)) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    var children = [Process]()
    defer { for child in children where child.isRunning { child.terminate() } }
    for (kind, id) in [("phone", phone), ("tablet", pad)] {
      try host.invite(director: kind == "tablet")
      let image = try XCTUnwrap(InvitationQR.image(XCTUnwrap(host.invitation)))
      let file = dir.appendingPathComponent(kind + ".png")
      try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        .write(to: file)
      let child = Process()
      child.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
      child.currentDirectoryURL = root
      child.arguments = [
        "-project", "TallyCam.xcodeproj", "-scheme", "TallyCam Operator", "-destination",
        "id=" + id, "-derivedDataPath", ".build/iphone", "-parallel-testing-enabled", "NO",
        "-only-testing:OperatorLiveTests/OperatorLiveTests/testMixedCrew", "-resultBundlePath",
        ".build/apple-crew-" + kind + "-" + wireID() + ".xcresult", "test-without-building",
      ]
      child.environment = env.merging(["TEST_RUNNER_TALLYCAM_CREW_QR": file.path]) { _, new in new }
      let log = root.appendingPathComponent(".build/apple-crew-" + kind + ".log")
      FileManager.default.createFile(atPath: log.path, contents: nil)
      let stream = try FileHandle(forWritingTo: log)
      child.standardOutput = stream
      child.standardError = stream
      try child.run()
      try stream.close()
      children.append(child)
    }
    for _ in 0..<1200 where children.contains(where: { $0.isRunning }) {
      try await Task.sleep(for: .milliseconds(100))
    }
    for c in children {
      XCTAssertFalse(c.isRunning)
      if !c.isRunning { XCTAssertEqual(c.terminationStatus, 0) }
    }
    XCTAssertEqual(host.rows("assignment").count, 1)
    XCTAssertEqual(host.history.filter { $0["text"] == "Camera ready" }.count, 1)
    XCTAssertEqual(host.rows("delivery").filter { $0["state"] == "acknowledged" }.count, 1)
  }
}
