import Foundation
import Security
import SessionCore
import TallyProtocol
import XCTest

@testable import DirectorHost

final class DirectorTests: XCTestCase {
  @MainActor func testPinnedPeersAndSessionRecovery() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = dir.appendingPathComponent("show.sqlite")
    let host = try Director(database: db, identity: { try HostIdentity.issue(host: $0) })
    let camera = wireID()
    let sid = wireID()
    let config = SwitcherSettings(model: "Synthetic fixture")
    try host.write(
      "switcher", id: sid, version: 0,
      fields: ["name": "Rehearsal", "profile": .text(config.model)], config: config)
    try host.write("camera", id: camera, version: 0, fields: ["name": "Initial", "source": nil])
    try host.start(port: 0, advertise: false)
    defer { if host.busy { try? host.stop() } }
    for _ in 0..<100 where host.observations[sid]?.phase != .ready {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(host.running, host.status)
    let originalPort = host.port
    let originalSession = host.session
    let epoch = host.epoch
    var invites = [JSON]()
    for director in [true, false, false] {
      try host.invite(director: director)
      invites.append(
        try JSONDecoder().decode(JSON.self, from: Data(XCTUnwrap(host.invitation).utf8)))
    }
    let configFile = dir.appendingPathComponent("clients.json")
    let input: JSON = ["invites": .array(invites), "camera": .text(camera), "switcher": .text(sid)]
    try JSONEncoder().encode(input).write(to: configFile)
    let script = try XCTUnwrap(
      Bundle.module.url(forResource: "peers", withExtension: "py", subdirectory: "Fixtures"))
    func peers(_ extra: [String] = []) async throws {
      let proc = Process()
      proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      proc.arguments = ["python3", script.path, configFile.path] + extra
      try proc.run()
      for _ in 0..<200 where proc.isRunning { try await Task.sleep(for: .milliseconds(100)) }
      if proc.isRunning {
        proc.terminate()
        XCTFail("Peer test timed out")
      }
      proc.waitUntilExit()
      XCTAssertEqual(proc.terminationStatus, 0)
    }
    try await peers()
    let resumeFile = dir.appendingPathComponent("resume.json")
    let saved = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: resumeFile))
    try host.grant(try XCTUnwrap(saved["revoked"]["id"].string), director: false, revoke: true)
    let originalIdentity = try XCTUnwrap(host.identity)
    host.networkFailed("Simulated listener loss")
    // Open the same committed database like a fresh process, without orderly session closure.
    let reopened = try Director(database: db, identity: { _ in originalIdentity })
    XCTAssertTrue(reopened.recoverable)
    XCTAssertEqual(reopened.session, originalSession)
    XCTAssertNotEqual(reopened.epoch, epoch)
    XCTAssertEqual(reopened.rows("assignment").count, 2)
    XCTAssertEqual(reopened.rows("delivery").filter { $0["state"] == "acknowledged" }.count, 2)
    XCTAssertEqual(reopened.row("cameraState", camera)["state"], "unknown")
    XCTAssertEqual(reopened.config(sid), config)
    try reopened.start(port: originalPort, advertise: false)
    for _ in 0..<100 where !reopened.running { try await Task.sleep(for: .milliseconds(20)) }
    try reopened.invite(director: false)
    let invite = try JSONDecoder().decode(
      JSON.self, from: Data(XCTUnwrap(reopened.invitation).utf8))
    let resumeConfig: JSON = ["invites": [invite]]
    try JSONEncoder().encode(resumeConfig).write(to: configFile)
    try await peers([resumeFile.path])
    XCTAssertEqual(reopened.rows("delivery").filter { $0["state"] == "acknowledged" }.count, 3)
    try reopened.stop()
    let stopped = try Director(database: db)
    XCTAssertFalse(stopped.recoverable)
    XCTAssertNotEqual(stopped.session, originalSession)
    XCTAssertEqual(stopped.rows("preset").count, 10)
  }
  func testKeychainIdentitySurvivesReloadAndLeafRenewal() throws {
    let host = wireID()
    let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
      kSecAttrService as String:"org.tallycam.director.tls.v1", kSecAttrAccount as String:host]
    let issued = try HostIdentity.load(host:host)
    defer { XCTAssertEqual(SecItemDelete(query as CFDictionary),errSecSuccess) }
    let loaded = try HostIdentity.load(host:host)
    XCTAssertEqual(issued.pin,loaded.pin)
    XCTAssertEqual(issued.leaf,loaded.leaf)
    let renewed = try HostIdentity.issue(host:host,previous:loaded)
    XCTAssertEqual(renewed.pin,loaded.pin)
    XCTAssertNotEqual(renewed.leaf,loaded.leaf)
    _ = try renewed.identity()
  }
  @MainActor func testStaleWriterCannotOverwriteCommittedConfiguration() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("session.sqlite")
    let host = try Director(database: url)
    let stale = try Director(database: url)
    let key = wireID()
    try host.write("camera", id: key, version: 0, fields: ["name": "Kept", "source": nil])
    XCTAssertThrowsError(
      try stale.write("camera", id: key, version: 0, fields: ["name": "Stale", "source": nil]))
    XCTAssertTrue(stale.status.contains("Storage error"))
    XCTAssertEqual(try Director(database: url).row("camera", key)["fields"]["name"], "Kept")
  }

  @MainActor func testInterruptedSQLiteWriterRecoversCommittedCamera() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("session.sqlite")
    let camera = wireID()
    do {
      let host = try Director(database: url)
      try host.write(
        "camera", id: camera, version: 0, fields: ["name": "Committed", "source": nil])
    }
    // Force dirty pages into the rollback journal, then exit without SQLite cleanup.
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    child.arguments = [
      "python3", "-c",
      """
      import sqlite3, os, sys
      db = sqlite3.connect(sys.argv[1])
      db.execute("PRAGMA cache_size=2")
      db.execute("BEGIN IMMEDIATE")
      db.execute("UPDATE session_v1 SET revision=revision+1,payload=zeroblob(2097152)")
      assert os.path.getsize(sys.argv[1] + "-journal") > 0
      os._exit(73)
      """, url.path,
    ]
    try child.run()
    child.waitUntilExit()
    XCTAssertEqual(child.terminationStatus, 73)
    let reopened = try Director(database: url)
    XCTAssertEqual(reopened.row("camera", camera)["fields"]["name"], "Committed")
  }
}
