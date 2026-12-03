@testable import DirectorHost
import SwiftUI
import TallyProtocol
import XCTest

@testable import TallyCam_Director

final class DirectorViewTests: XCTestCase {
  @MainActor func testDashboardWithLiveFixtureInBothAppearances() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(wireID())
    defer { try? FileManager.default.removeItem(at: dir) }
    let host = try Director(database: dir.appendingPathComponent("studio.sqlite"),
                            identity: { try HostIdentity.issue(host: $0) })
    let switcher = wireID()
    let settings = SwitcherSettings(model: "Synthetic fixture")
    try host.write("switcher", id: switcher, version: 0,
                   fields: ["name": "Studio", "profile": .text(settings.model)], config: settings)
    for (index, name) in ["Wide", "Stage left", "Stage right", "Overhead"].enumerated() {
      try host.write("camera", id: wireID(), version: 0,
                     fields: ["name": .text(name), "source": ["switcherId": .text(switcher),
                                                              "inputId": .text(String(index + 1))]])
    }
    try host.start(port: 0, advertise: false)
    defer { try? host.stop() }
    for _ in 0..<100 where !host.rows("cameraState").contains(where: { $0["state"] == "program" }) {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(host.rows("cameraState").contains { $0["state"] == "preview" })
    XCTAssertTrue(host.rows("cameraState").contains { $0["state"] == "program" })
    for (scheme, width, height) in [(ColorScheme.light, 1140, 760), (.dark, 1140, 760), (.light, 830, 550)] {
      let view = NSHostingView(rootView: Console(host: host).environment(\.colorScheme, scheme))
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      window.contentView = view
      view.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      let image = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
                                uniformTypeIdentifier: "public.png")
      image.name = scheme == .dark ? "Live dashboard dark" : "Live dashboard light"
      if width == 830 { image.name = "Compact dashboard" }
      image.lifetime = .keepAlways
      add(image)
      window.contentView = nil
    }
  }
  @MainActor func testRenderSevenScreensWithConfiguredCamera() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try autoreleasepool {
      let host = try Director(database: dir.appendingPathComponent("test.sqlite"))
      try host.write(
        "camera", id: wireID(), version: 0, fields: ["name": "Studio left", "source": nil])
      for screen in Screen.allCases {
        let view = NSHostingView(rootView: Console(host: host, screen: screen))
        let window = NSWindow(
          contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 800)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 5000)
        let image = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        image.name = screen.rawValue
        image.lifetime = .keepAlways
        add(image)
      }
    }
  }
}
