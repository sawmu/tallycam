import AppKit
import Foundation
import TallyProtocol
import XCTest
@testable import DirectorHost

final class AndroidOperatorTests: XCTestCase {
  @MainActor func testAndroidEmulatorPairsAndRestores() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let serial = env["TALLYCAM_ANDROID_EMULATOR"], serial.hasPrefix("emulator-"),
      let sdk = env["ANDROID_HOME"] else { throw XCTSkip("Requires an Android emulator with the debug and test APKs installed") }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: folder) }
    var tls: HostIdentity?
    let host = try Director(database: folder.appendingPathComponent("trial.sqlite"),
                            identity: { hostID in
                              if let tls { return tls }
                              let created = try HostIdentity.issue(host: hostID)
                              tls = created
                              return created
                            })
    let source = wireID(), camera = wireID()
    let config = SwitcherSettings(model: "Synthetic fixture")
    try host.write("switcher", id: source, version: 0,
                   fields: ["name": "Rehearsal", "profile": .text(config.model)], config: config)
    try host.write("camera", id: camera, version: 0,
                   fields: ["name": "Android rehearsal", "source": ["switcherId": .text(source), "inputId": "1"]])
    try host.start(port: 0, advertise: false)
    defer { try? host.stop() }
    for _ in 0..<100 where !host.running { try await Task.sleep(for: .milliseconds(50)) }
    func adb(_ args: [String]) -> Process {
      let child = Process()
      child.executableURL = URL(fileURLWithPath: sdk + "/platform-tools/adb")
      child.arguments = ["-s", serial] + args
      return child
    }
    // A busy emulator can trail the host clock. Wait for the freshly issued test certificate
    // to become valid on the device before issuing the short-lived pairing invitation.
    let issued = Int(Date().timeIntervalSince1970)
    var clockReady = false
    for _ in 0..<120 {
      let date = adb(["shell", "date", "+%s"])
      let clock = Pipe()
      date.standardOutput = clock
      try date.run()
      let raw = clock.fileHandleForReading.readDataToEndOfFile()
      date.waitUntilExit()
      if let seconds = Int(String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
         seconds >= issued { clockReady = true; break }
      try await Task.sleep(for: .seconds(1))
    }
    XCTAssertTrue(clockReady, "Emulator clock must reach the test certificate validity window")
    let tablet = env["TALLYCAM_ANDROID_TABLET"] == "1"
    try host.invite(director: tablet)
    let raw = try XCTUnwrap(host.invitation).replacingOccurrences(of: "127.0.0.1", with: "10.0.2.2")
    let image = try XCTUnwrap(InvitationQR.image(raw))
    let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    let stage = adb(["shell", "-T", "run-as org.tallycam.android sh -c 'mkdir -p files && cat > files/trial-invitation.png'"])
    let input = Pipe()
    stage.standardInput = input
    try stage.run()
    input.fileHandleForWriting.write(png)
    try input.fileHandleForWriting.close()
    stage.waitUntilExit()
    XCTAssertEqual(stage.terminationStatus, 0)
    let trial = adb(["shell", "am", "instrument", "-w", "-e", "class", "org.tallycam.android.MacSessionTest", "org.tallycam.android.test/androidx.test.runner.AndroidJUnitRunner"])
    let output = Pipe()
    trial.standardOutput = output
    try trial.run()
    defer { if trial.isRunning { trial.terminate() } }
    var interrupted = false
    var assigned = false
    for _ in 0..<450 where trial.isRunning {
      if !assigned, let device = host.rows("device").first(where: { $0["id"].string != host.id })?["id"].string {
        try host.write("assignment", id: device, version: 0, fields: ["cameraId": .text(camera)])
        try host.send(target: ["kind": "all"], text: "Hold camera")
        assigned = true
      }
      if !interrupted && host.history.contains(where: { $0["text"] == "Reconnection trial" }) {
        interrupted = true
        let port = host.port
        host.networkFailed("Simulated LAN interruption")
        try await Task.sleep(for: .seconds(2))
        try host.start(port: port, advertise: false)
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    XCTAssertFalse(trial.isRunning)
    if trial.isRunning { return }
    let result = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    XCTAssertTrue(host.history.contains { $0["text"] == "Holding camera" }, result)
    XCTAssertTrue(host.rows("delivery").contains { $0["state"] == "acknowledged" }, result)
    if tablet {
      XCTAssertTrue(host.history.contains { $0["text"] == "Tablet cue" }, result)
      XCTAssertTrue(host.rows("camera").contains { $0["fields"]["name"] == "Android B" }, result)
    }
    XCTAssertTrue(interrupted, result)
    XCTAssertTrue(assigned, result)
    XCTAssertTrue(result.contains("OK (1 test)"), result)
  }
}
