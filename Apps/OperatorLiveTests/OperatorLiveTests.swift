import CoreImage
import Security
import SwiftUI
import TallyProtocol
import UIKit
import XCTest

@testable import TallyCam_Operator

final class OperatorLiveTests: XCTestCase {
  private func decodeInvitation(_ path: String) throws -> String {
    let image = try XCTUnwrap(CIImage(contentsOf: URL(fileURLWithPath: path)))
    let decoder = try XCTUnwrap(
      CIDetector(
        ofType: CIDetectorTypeQRCode, context: CIContext(options: [.useSoftwareRenderer: true]),
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
    let invite = try XCTUnwrap(
      (decoder.features(in: image).first as? CIQRCodeFeature)?.messageString,
      "Decode Mac invitation QR")
    return invite
  }
  @MainActor private func captureStation(_ station: Operator, name: String) {
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    let size = tablet ? CGSize(width: 1194, height: 834) : CGSize(width: 390, height: 844)
    let controller = UIHostingController(rootView: StationView(station: station, tablet: tablet))
    let window = UIWindow(frame: CGRect(origin: .zero, size: size))
    window.rootViewController = controller
    window.isHidden = false
    controller.view.frame = window.bounds
    controller.view.layoutIfNeeded()
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
    }
    let attachment = XCTAttachment(image: image)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
    window.isHidden = true
  }
  @MainActor func testLiveDirector() async throws {
    guard let path = ProcessInfo.processInfo.environment["TALLYCAM_TRIAL_FILE"] else {
      throw XCTSkip("Run with a synthetic Director fixture using the Stage 5 verification command")
    }
    let invite = try decodeInvitation(path)
    let trial = URL(fileURLWithPath: path).deletingLastPathComponent()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let account = UUID().uuidString
    defer { SecItemDelete(Pairing.query(account: account) as CFDictionary) }
    var tallyPulses = 0
    var vibrationCount = 0
    let station = Operator(
      directory: dir, load: { try Pairing.load(account: account) },
      save: { try $0.save(account: account) }, tallyPulse: { tallyPulses += 1 }, alertTalkback: { vibrationCount += 1 })
    station.foreground(true)
    defer { station.foreground(false) }
    try station.pair(invite, route: "")
    func wait(attempts: Int = 160, line: UInt = #line, _ condition: () -> Bool) async throws {
      for _ in 0..<attempts {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(100))
      }
      XCTFail("Timed out. Operator status: " + station.status, line: line)
      throw NSError(domain: "Operator integration", code: 1)
    }
    if UIDevice.current.userInterfaceIdiom == .pad {
      try await wait { station.directorReady }
      let device = station.pairing?.device
      station.foreground(false)
      for legacy in [false, true] {
        if legacy {
          var oldPair = try XCTUnwrap(Pairing.load(account: account))
          oldPair.preferredMode = nil
          try oldPair.save(account: account)
        }
        let relaunched = Operator(directory: dir, load: { try Pairing.load(account: account) },
                                  save: { try $0.save(account: account) })
        relaunched.foreground(true)
        defer { relaunched.foreground(false) }
        try await wait { relaunched.directorReady }
        XCTAssertEqual(relaunched.pairing?.device, device)
        XCTAssertEqual(try Pairing.load(account: account)?.preferredMode, "director")
      }
      station.foreground(true)
      try await wait { station.directorReady }
      station.chooseMode("operator")
      try await wait { station.status == "Connected" && station.mode == "operator" }
      try Data().write(to: trial.appendingPathComponent("operator-ready"))
    }
    try await wait {
      ["program", "preview", "standby"].contains(station.tally) && station.messages.count == 1
    }
    XCTAssertEqual(vibrationCount, 1)
    captureStation(station, name: "Operator with incoming talkback")
    let mid = try XCTUnwrap(station.messages.first)
    XCTAssertEqual(station.incomingTalkbackID, mid)
    station.mark(mid, seen: false)
    XCTAssertEqual(station.client?.receiptStates[mid], "acknowledged")
    station.reply(mid, text: "Ready on camera")
    try await wait { station.detail == "Reply sent" }
    let savedID = station.pairing?.device
    let originalSession = try XCTUnwrap(station.client?.session)
    let originalEpoch = try XCTUnwrap(station.client?.epoch)
    let offline = trial.appendingPathComponent("offline")
    let clock = ContinuousClock()
    let start = ContinuousClock.now
    try Data().write(to: offline)
    defer { try? FileManager.default.removeItem(at: offline) }
    try await wait { station.tally == "unknown" && station.client?.stream == nil }
    let elapsed = start.duration(to: clock.now)
    XCTAssertLessThan(elapsed, .milliseconds(4500))
    print("Stage 7 interruption to UNKNOWN:", elapsed)
    try Data().write(to: trial.appendingPathComponent("restart"))
    try await wait {
      FileManager.default.fileExists(atPath: trial.appendingPathComponent("resumed").path)
    }
    XCTAssertEqual(station.tally, "unknown")
    try FileManager.default.removeItem(at: offline)
    try await wait {
      station.camera != nil && station.tally != "unknown" && station.messages.count == 2
    }
    XCTAssertEqual(station.client?.session, originalSession)
    XCTAssertNotEqual(try XCTUnwrap(station.client?.epoch), originalEpoch)
    XCTAssertEqual(station.client?.receiptStates[mid], "acknowledged")
    let restored = station.messages.filter {
      station.client?.inbox[$0]?["text"] == "Cue across restart"
    }
    XCTAssertEqual(restored.count, 1)
    XCTAssertEqual(vibrationCount, 2)
    station.mark(try XCTUnwrap(restored.first), seen: false)
    try await wait { station.client?.pendingReceipts.isEmpty == true }
    XCTAssertEqual(station.pairing?.device, savedID)
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(station.directorGrant)
      station.chooseMode("director")
      try await wait { station.directorReady }
      XCTAssertFalse(station.records("switcher").isEmpty)
      let cameraID = wireID()
      let create: JSON = [
        "kind": "camera", "resourceId": .text(cameraID), "operation": "create",
        "expectedVersion": 0, "fields": ["name": "Tablet angle", "source": nil],
      ]
      station.command("resource.write", create)
      try await wait { station.records("camera").contains { $0["id"].string == cameraID } }
      for (section, width) in [("Cameras", 1194), ("Talkback", 1194), ("Talkback", 480),
                               ("Devices", 834), ("Switchers", 834), ("Diagnostics", 834)] {
        if section == "Devices" {
          station.invitePhone()
          try await wait { station.phoneInvitation != nil }
        }
        let size = CGSize(width: CGFloat(width), height: 834)
        let content = TabletDirector(station: station, initialSection: section).environment(
          \.horizontalSizeClass, size.width < 600 ? .compact : .regular)
        let controller = UIHostingController(rootView: content)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = controller
        window.isHidden = false
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        if section == "Devices" { try await Task.sleep(for: .milliseconds(450)) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
          controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        if section == "Devices" {
          let qrFile = dir.appendingPathComponent("tablet-code.png")
          try XCTUnwrap(image.pngData()).write(to: qrFile)
          XCTAssertEqual(try decodeInvitation(qrFile.path), station.phoneInvitation)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "Director " + section + " at " + String(Int(size.width)) + " points"
        attachment.lifetime = .keepAlways
        add(attachment)
        window.isHidden = true
        try await Task.sleep(for: .milliseconds(200))
      }
      station.command("resource.write", create)
      try await wait { station.detail.contains("Another director") }
      station.command(
        "talk.send",
        ["messageId": .text(wireID()), "target": ["kind": "all"], "text": "Tablet cue"])
      try await wait { station.detail == "Mac confirmed" }
      station.chooseMode("operator")
      try await wait { station.camera != nil && station.status == "Connected" }
      XCTAssertTrue(station.records("switcher").isEmpty)
      station.chooseMode("director")
      try await wait { station.directorReady }
      try Data().write(to: trial.appendingPathComponent("downgrade"))
      try await wait {
        station.mode == "operator" && station.status == "Connected" && !station.directorGrant
      }
      XCTAssertTrue(station.records("camera").isEmpty)
      XCTAssertEqual(station.pairing?.device, savedID)
    }
    try await wait(attempts: 210) { station.tally == "standby" }
    let beforePreview = tallyPulses
    for state in ["preview", "program"] {
      try await wait(attempts: 210) { station.tally == state }
      try await Task.sleep(for: .milliseconds(1100))
      XCTAssertEqual(tallyPulses - beforePreview, state == "preview" ? 1 : 3)
      captureStation(station, name: "Camera tile " + state)
    }
    station.foreground(false)
    XCTAssertEqual(station.tally, "unknown")
    station.foreground(true)
    try await wait {
      station.messages.contains(mid) && station.client?.receiptStates[mid] == "acknowledged"
    }
  }

  @MainActor func testMixedCrew() async throws {
    guard let file = ProcessInfo.processInfo.environment["TALLYCAM_CREW_QR"] else {
      throw XCTSkip("Requires the mixed Apple session fixture")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    var pair: Pairing?
    let station = Operator(directory: dir, load: { pair }, save: { pair = $0 })
    station.foreground(true)
    defer { station.foreground(false) }
    try station.pair(decodeInvitation(file), route: "")
    func wait(_ label: String, _ condition: () -> Bool) async throws {
      for _ in 0..<400 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(100))
      }
      XCTFail(label + " · " + station.status)
      throw NSError(domain: label, code: 1)
    }
    try await wait("Authorisation") { station.status == "Connected" }
    if UIDevice.current.userInterfaceIdiom == .pad {
      station.chooseMode("director")
      try await wait("Phone joined") {
        station.records("device").contains { $0["role"] == "operator" && $0["online"] == true }
      }
      let phone = try XCTUnwrap(
        station.records("device").first { $0["role"] == "operator" }?["id"].string)
      let camera = try XCTUnwrap(station.records("camera").first?["id"].string)
      station.command(
        "resource.write",
        [
          "kind": "assignment", "resourceId": .text(phone), "expectedVersion": 0,
          "operation": "create", "fields": ["cameraId": .text(camera)],
        ])
      try await wait("Mac published assignment") {
        station.records("assignment").contains { $0["id"].string == phone }
      }
      let cue = wireID()
      station.command(
        "talk.send",
        [
          "messageId": .text(cue), "target": ["kind": "cameras", "cameraIds": [.text(camera)]],
          "text": "Confirm camera ready",
        ])
      try await wait("Acknowledgement and reply from iPhone") {
        station.records("delivery").contains {
          $0["messageId"].string == cue && $0["recipientId"].string == phone
            && $0["state"] == "acknowledged"
        } && station.messages.contains { station.client?.inbox[$0]?["text"] == "Camera ready" }
      }
    } else {
      station.chooseMode("director")
      XCTAssertEqual(station.mode, "operator")
      try await wait("Assigned camera and iPad instruction") {
        station.tally != "unknown" && !station.messages.isEmpty
      }
      let cue = try XCTUnwrap(station.messages.first)
      XCTAssertEqual(station.client?.inbox[cue]?["text"], "Confirm camera ready")
      station.mark(cue, seen: false)
      station.reply(cue, text: "Camera ready")
      try await wait("Mac accepted reply") { station.detail == "Reply sent" }
    }
  }
}
