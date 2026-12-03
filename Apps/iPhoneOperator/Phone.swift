import AVFoundation
import SwiftUI
import TallyProtocol
import VisionKit

@main struct TallyCamOperatorApp: App {
  @StateObject private var station = Operator()
  @StateObject private var watch = WatchBridge()
  @Environment(\.scenePhase) private var phase
  @AppStorage("didFinishWelcome") private var didFinishWelcome = false
  @State private var checkedPairing = false

  #if DEBUG
    init() {
      if ProcessInfo.processInfo.environment["TALLYCAM_TEST_RESET_WELCOME"] == "1" {
        UserDefaults.standard.removeObject(forKey: "didFinishWelcome")
      }
    }
  #endif

  private var tablet: Bool { UIDevice.current.userInterfaceIdiom == .pad }
  private var alreadyPaired: Bool { station.pairing.map { $0.inviteId == nil } ?? false }
  var body: some Scene {
    WindowGroup {
      Group {
        if tablet && station.mode == "director" {
          TabletDirector(station: station)
        } else if didFinishWelcome || alreadyPaired {
          StationView(station: station, tablet: tablet)
        } else if checkedPairing {
          OperatorWelcome(station: station, tablet: tablet) { didFinishWelcome = true }
        } else {
          TabletConsoleBackdrop().ignoresSafeArea()
        }
      }
      .onChange(of: phase, initial: true) { _, value in
        station.foreground(value == .active)
        if value == .active { checkedPairing = true }
        UIApplication.shared.isIdleTimerDisabled = value == .active
      }
      .onChange(of: alreadyPaired) { _, paired in
        if paired { didFinishWelcome = true }
      }
      .onAppear { watch.attach(station) }
      .onChange(of: station.revision) { watch.update(station) }
    }
  }
}
private struct OperatorWelcome: View {
  @ObservedObject var station: Operator
  let tablet: Bool
  let skip: () -> Void
  private enum PairingSheet: Int, Identifiable {
    case guide, form
    var id: Int { rawValue }
  }
  @State private var pairingSheet: PairingSheet?

  var body: some View {
    GeometryReader { geometry in
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          introduction
          features
          if station.pairing != nil {
            Label(station.status, systemImage: "link").font(.footnote)
              .accessibilityAddTraits(.updatesFrequently)
          }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(24)
        .frame(minHeight: max(0, geometry.size.height - 140))
        .frame(maxWidth: .infinity)
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        actions
          .frame(maxWidth: 520)
          .padding(.horizontal, 24)
          .padding(.vertical, 12)
          .frame(maxWidth: .infinity)
          .background(.regularMaterial)
      }
    }
    .background { TabletConsoleBackdrop().ignoresSafeArea() }
    .preferredColorScheme(.dark)
    .tint(consoleTint)
    .sheet(item: $pairingSheet) { sheet in
      switch sheet {
      case .guide:
        PairingGuide(tablet: tablet) { pairingSheet = .form }
      case .form:
        PairForm(station: station, tablet: tablet)
      }
    }
  }

  private var introduction: some View {
    VStack(alignment: .leading, spacing: 12) {
      Image(systemName: "video.fill")
        .font(.title2)
        .foregroundStyle(consoleTint)
        .frame(width: 56, height: 56)
        .operatorGlass(radius: 18)
        .accessibilityHidden(true)
      Text("Welcome to TallyCam")
        .font(.largeTitle.bold())
        .accessibilityAddTraits(.isHeader)
      Text("Join a live production from your camera position.")
        .font(.headline)
      Text("Connect to the same network as your Mac Director. Ask the director for a pairing invitation.")
        .foregroundStyle(.secondary)
      Button {
        pairingSheet = .guide
      } label: {
        Label("How to pair", systemImage: "play.circle").frame(minHeight: 44)
      }
    }
  }

  private var features: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label {
        VStack(alignment: .leading, spacing: 6) {
          Text("Camera tally").font(.headline)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { preview; live }
            VStack(alignment: .leading, spacing: 6) { preview; live }
          }
        }
      } icon: {
        Image(systemName: "viewfinder").foregroundStyle(consoleTint).accessibilityHidden(true)
      }
      Divider()
      Label {
        VStack(alignment: .leading, spacing: 4) {
          Text("Camera Talkback").font(.headline)
          Text("Receive a cue, acknowledge it, or send a reply.").foregroundStyle(.secondary)
        }
      } icon: {
        Image(systemName: "waveform").foregroundStyle(consoleTint).accessibilityHidden(true)
      }
    }.deskPanel()
  }

  private var preview: some View {
    Label("Preview", systemImage: "circle.fill").foregroundStyle(.green)
  }

  private var live: some View {
    Label("Live", systemImage: "record.circle").foregroundStyle(.red)
  }

  private var actions: some View {
    VStack(spacing: 4) {
      Button {
        pairingSheet = .form
      } label: {
        Label("Pair with Mac", systemImage: "qrcode.viewfinder")
          .font(.headline)
          .foregroundStyle(.black)
          .frame(maxWidth: .infinity, minHeight: 44)
      }.directorButton(prominent: true)
      Button(action: skip) {
        Text("Set up later")
          .frame(maxWidth: .infinity, minHeight: 44)
          .contentShape(Rectangle())
      }
    }
  }
}

private struct PairingGuide: View {
  let tablet: Bool
  let openPairing: () -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var step = 0

  private let titles = ["Create an invitation", "Scan the pairing QR code", "Confirm the connection"]
  private let instructions = [
    "Start a session in TallyCam Director on your Mac. In Device Manager, choose your role and select Create invitation. A connected iPad director can also create an operator code in Devices.",
    "Connect this device to the same network as your Mac. In the pairing form, tap Scan pairing QR and point the camera at the code. You can also paste the invitation.",
    "Once the invitation appears in the form, tap Pair with Director. If it expired, create a new invitation on the Mac."
  ]

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          HStack(spacing: 18) {
            ZStack {
              Image(systemName: "desktopcomputer").font(.system(size: 65))
              Image(systemName: "qrcode").font(.system(size: 22)).offset(y: -6)
            }
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            ZStack {
              Image(systemName: tablet ? "ipad" : "iphone").font(.system(size: 56))
              if step == 1 {
                Image(systemName: "viewfinder").font(.body)
                  .overlay {
                    if !reduceMotion {
                      Capsule().fill(consoleTint).frame(width: 18, height: 2)
                        .phaseAnimator([false, true]) { line, down in
                          line.offset(y: down ? 7 : -7)
                        } animation: { _ in .easeInOut(duration: 1.2) }
                    }
                  }
              } else if step == 2 {
                Image(systemName: "checkmark").font(.body.bold())
              }
            }
            .foregroundStyle(step == 0 ? Color.secondary : consoleTint)
          }
          .foregroundStyle(consoleTint)
          .frame(maxWidth: .infinity, minHeight: 144)
          .operatorGlass(radius: 24)
          .accessibilityHidden(true)
          Text("Step \(step + 1) of 3").font(.subheadline).foregroundStyle(.secondary)
          Text(titles[step]).font(.title.bold()).accessibilityAddTraits(.isHeader)
          Text(instructions[step]).font(.body)
        }
        .frame(maxWidth: 480, alignment: .leading).padding(24)
        .frame(maxWidth: .infinity)
      }
      .safeAreaInset(edge: .bottom) {
        HStack {
          if step > 0 { Button("Back") { advance(-1) }.frame(minHeight: 44) }
          Spacer()
          Button(step == 2 ? "Open pairing" : "Next") {
            if step == 2 { openPairing() } else { advance(1) }
          }.directorButton(prominent: true)
        }.frame(maxWidth: 480).padding()
      }
      .background { TabletConsoleBackdrop().ignoresSafeArea() }
      .navigationTitle("How to pair").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Close") { dismiss() } }
    }
    .preferredColorScheme(.dark)
  }

  private func advance(_ delta: Int) {
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) { step += delta }
  }
}

extension View {
  @ViewBuilder func operatorGlass(radius: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if #available(iOS 26, *) {
      glassEffect(.regular, in: shape)
    } else {
      background(.regularMaterial, in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(0.14)))
    }
  }
}

struct OperatorBackdrop: View {
  var body: some View {
    LinearGradient(colors: [Color(red: 0.08, green: 0.19, blue: 0.24),
                            Color(red: 0.035, green: 0.06, blue: 0.09),
                            Color(red: 0.14, green: 0.12, blue: 0.21)],
                   startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
  }
}

struct StationView: View {
  @ObservedObject var station: Operator
  var tablet = false
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var expanded = false
  @State private var settings = false
  @State private var response = ""
  @State private var replyTo: String?
  @State private var noticeID: String?
  private let incomingTint = Color(red: 0.48, green: 0.73, blue: 1)
  var body: some View {
    Group {
      if tablet {
        tabletWorkspace
      } else {
        phoneWorkspace
      }
    }.preferredColorScheme(.dark)
      .overlay(alignment: .top) {
        Group {
          if let message = noticeMessage {
            talkbackBanner(message)
              .id(noticeID)
              .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
          }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.83), value: noticeID)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: noticeMessage != nil)
      }
      .onChange(of: station.incomingTalkbackID) { _, id in
        noticeID = id
        if id != nil { AccessibilityNotification.Announcement("New Talkback message").post() }
      }
      .task(id: noticeID) {
        guard noticeID != nil else { return }
        do {
          try await Task.sleep(for: .seconds(4))
          noticeID = nil
        } catch {
          // A later cue has replaced this notice, or the workspace has closed.
        }
      }
      .sheet(isPresented: $settings) { PairForm(station: station, tablet: tablet) }
  }

  private var noticeMessage: String? {
    guard let noticeID, station.messages.contains(noticeID),
          station.client?.receiptStates[noticeID] != "acknowledged"
    else { return nil }
    return station.client?.inbox[noticeID]?["text"].string
  }

  private func talkbackBanner(_ message: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: "waveform")
        .font(.headline).foregroundStyle(incomingTint)
        .frame(width: 36, height: 36)
        .background(incomingTint.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text("New Talkback message").font(.subheadline.weight(.semibold))
          .foregroundStyle(incomingTint)
        Text(message).font(.body).lineLimit(2)
      }
      Spacer(minLength: 0)
    }
    .padding(14)
    .operatorGlass(radius: 24)
    .frame(maxWidth: 440)
    .padding(.horizontal, 12)
    .padding(.top, 8)
    .allowsHitTesting(false)
  }

  private var phoneWorkspace: some View {
    GeometryReader { geo in
      let wide = geo.size.width > geo.size.height
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Label(
            station.status + (station.latency.map { " · " + String($0) + " ms" } ?? ""),
            systemImage: station.status == "Connected"
              ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
          .font(.subheadline.weight(.semibold))
          Spacer(minLength: 4)
          Button {
            expanded.toggle()
          } label: {
            Image(
              systemName: expanded
                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
            ).frame(minWidth: 44, minHeight: 44)
          }.accessibilityLabel(expanded ? "Show talkback" : "Full-screen tally")
          Button {
            settings = true
          } label: {
            Label(station.pairing == nil ? "Pair" : "Connection", systemImage: "link").frame(
              minHeight: 44)
          }
        }.padding(.horizontal, 14).padding(.vertical, 3).operatorGlass(radius: 28)
        if expanded {
          tally
        } else if wide {
          HStack(spacing: 12) {
            tally
            talk.frame(maxWidth: geo.size.width * 0.40)
          }
        } else {
          tally.frame(minHeight: geo.size.height * 0.43)
          talk
        }
      }.padding(16)
    }.background(OperatorBackdrop())
  }

  private var tabletWorkspace: some View {
    GeometryReader { geo in
      let split = geo.size.width >= 850 && !typeSize.isAccessibilitySize
      VStack(spacing: 0) {
        tabletHeader
        if expanded {
          tally.padding(24)
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              ViewThatFits(in: .horizontal) {
                HStack { Text("Camera").font(.largeTitle.bold()); Spacer(); tabletConnection }
                VStack(alignment: .leading, spacing: 8) {
                  Text("Camera").font(.largeTitle.bold())
                  tabletConnection
                }
              }
              if split {
                HStack(alignment: .top, spacing: 16) {
                  tally.frame(height: max(340, min(geo.size.height * 0.62, 560)))
                  talkContent.deskPanel().frame(width: min(390, geo.size.width * 0.36))
                }
              } else {
                tally.frame(height: 300)
                talkContent.deskPanel()
              }
            }.padding(geo.size.width >= 800 ? 28 : 16)
              .frame(maxWidth: 1420).frame(maxWidth: .infinity)
          }.scrollDismissesKeyboard(.interactively)
        }
      }.background { TabletConsoleBackdrop().ignoresSafeArea() }
        .tint(consoleTint)
    }
  }

  private var tabletHeader: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 16) {
        TabletConsoleBrand(mode: "Operator").fixedSize()
        Spacer(minLength: 0)
        HStack(spacing: 4) {
          Button { expanded.toggle() } label: {
            Label(expanded ? "Show talkback" : "Full-screen tally",
                  systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
              .padding(.horizontal, 12).frame(minHeight: 44)
          }
          Button { settings = true } label: {
            Label(station.pairing == nil ? "Pair" : "Connection", systemImage: "link")
              .padding(.horizontal, 12).frame(minHeight: 44)
          }
        }.buttonStyle(.plain).font(.subheadline.weight(.medium))
          .padding(4).directorGlass(in: Capsule()).fixedSize()
        Spacer(minLength: 0)
        if station.directorGrant { directorMode.directorButton().fixedSize() }
      }
      HStack {
        TabletConsoleBrand(mode: "Operator")
        Spacer()
        Menu {
          Button(expanded ? "Show talkback" : "Full-screen tally") { expanded.toggle() }
          Button(station.pairing == nil ? "Pair" : "Connection") { settings = true }
          if station.directorGrant {
            Divider()
            directorMode
          }
        } label: {
          Label("Controls", systemImage: "chevron.down")
            .padding(12).directorGlass(in: Capsule(), interactive: true)
        }
      }
    }.padding(.horizontal, 20).padding(.vertical, 10)
      .frame(maxWidth: 1420).frame(maxWidth: .infinity)
  }

  private var directorMode: some View {
    Button { station.chooseMode("director") } label: {
      Label("Director mode", systemImage: "arrow.left.arrow.right")
    }.font(.subheadline)
  }

  private var tabletConnection: some View {
    Label(station.status + (station.latency.map { " · \($0) ms" } ?? ""),
          systemImage: station.status == "Connected" ? "link" : "link.badge.plus")
      .font(.caption.weight(.semibold))
      .foregroundStyle(station.status == "Connected" ? consoleTint : .secondary)
      .padding(.horizontal, 12).padding(.vertical, 7).directorGlass(in: Capsule())
  }

  var tally: some View {
    let state = station.tally
    let color: Color =
      switch state {
      case "program": Color(red: 0.76, green: 0.045, blue: 0.10)
      case "preview": Color(red: 0.015, green: 0.45, blue: 0.20)
      case "amber": Color(red: 0.48, green: 0.29, blue: 0)
      default: Color(red: 0.13, green: 0.20, blue: 0.25)
      }
    let title = switch state {
    case "program": "LIVE"
    case "messagingOnly": "Talkback only"
    default: state.uppercased()
    }
    let radius: CGFloat = tablet ? 20 : 28
    return VStack(alignment: .leading, spacing: 12) {
      Label(station.cameraFields["name"].string ?? "Camera unassigned", systemImage: "video.fill")
        .font(.headline).foregroundStyle(.white.opacity(0.92))
      Spacer(minLength: 0)
      Text(title).foregroundStyle(.white).font(
        .system(size: 76, weight: .black, design: .rounded)
      ).minimumScaleFactor(0.35).lineLimit(1)
      if let input = station.cameraFields["source"]["inputId"].string {
        Text(
          "Switcher "
            + String((station.cameraFields["source"]["switcherId"].string ?? "").prefix(8))
            + " · Input " + input
        ).font(.callout.monospaced()).lineLimit(2)
      }
    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).background(
      color,
      in: RoundedRectangle(cornerRadius: radius))
      .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(0.22)))
      .overlay(alignment: .topTrailing) {
        Image(systemName: "viewfinder").font(.system(size: 56, weight: .ultraLight))
          .foregroundStyle(.white.opacity(0.16)).padding(20).accessibilityHidden(true)
      }
  }
  var talk: some View {
    ScrollView {
      talkContent.padding(18)
    }.operatorGlass(radius: 26)
  }

  private var talkContent: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Camera Talkback", systemImage: "waveform").font(.title3.bold())
      if station.messages.isEmpty { Text("No current messages").foregroundStyle(.secondary) }
      ForEach(station.messages, id: \.self) { id in
        let text = station.client?.inbox[id]?["text"].string ?? ""
        let receipt = station.client?.receiptStates[id]
        let acknowledged = receipt == "acknowledged"
        let shape = RoundedRectangle(cornerRadius: 18)
        VStack(alignment: .leading, spacing: 10) {
          Text(text).font(.title3.weight(.semibold))
          if receipt == "delivered" {
            Button("Mark seen") { station.mark(id, seen: true) }
          }
          HStack {
            Button(acknowledged ? "Acknowledged" : "Acknowledge") { station.mark(id, seen: false) }
              .disabled(acknowledged)
            Button("Reply") {
              replyTo = id
              response = ""
            }
          }.buttonStyle(.bordered).controlSize(.large)
          if replyTo == id {
            HStack {
              ForEach(["Ready", "Copy", "Stand by"], id: \.self) { quick in
                Button(quick) {
                  station.reply(id, text: quick)
                  replyTo = nil
                }
              }
            }.buttonStyle(.bordered)
            TextField("Reply to director", text: $response).textFieldStyle(.roundedBorder)
            Button("Send reply") {
              station.reply(id, text: response)
              replyTo = nil
            }.disabled(response.isEmpty || response.utf8.count > 2048)
          }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
          .background(acknowledged ? Color.white.opacity(0.055) : incomingTint.opacity(0.18), in: shape)
          .overlay { shape.strokeBorder(acknowledged ? .white.opacity(0.08) : incomingTint.opacity(0.55)) }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: acknowledged)
      }
      if !station.detail.isEmpty { Text(station.detail).font(.footnote) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
struct PairForm: View {
  @ObservedObject var station: Operator
  var tablet = false
  @Environment(\.dismiss) var dismiss
  @State var invitation = ""
  @State var route = ""
  @State var error = ""
  @State var scan = false
  @StateObject private var discovery = Discovery()
  @State private var name: String

  init(station: Operator, tablet: Bool = false) {
    self.station = station
    self.tablet = tablet
    _name = State(initialValue: station.displayName)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Your name", text: $name)
            .textContentType(.name).textInputAutocapitalization(.words)
          if station.supportsRename, station.status == "Connected" {
            Button("Save name") { station.rename(name) }
              .disabled(!Operator.validName(name) || name.trimmingCharacters(in: .whitespacesAndNewlines) == station.displayName)
          } else if station.status == "Connected" {
            Text("Update the Mac Director to rename an already paired device.").font(.footnote)
          }
        } header: { Text("Crew name") } footer: {
          Text("The director sees this name in Devices and Talkback.")
        }
        Section("Director invitation") {
          if tablet {
            Text("For Director mode, choose Director in Device Manager on the Mac and create an invitation. If this iPad is already paired, change its role to Director on the Mac and reconnect here.")
          } else {
            Text("Scan an invitation from Mac Device Manager or from Devices in iPad Director mode.")
          }
          if DataScannerViewController.isSupported {
            Button("Scan pairing QR") {
              Task {
                if await AVCaptureDevice.requestAccess(for: .video),
                  DataScannerViewController.isAvailable
                {
                  scan = true
                } else {
                  error =
                    "Camera unavailable. Paste the invitation or enable Camera access in Settings."
                }
              }
            }
          }
          TextField("Paste invitation", text: $invitation, axis: .vertical).lineLimit(2...4)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
        }
        Section("Network") {
          Button("Find nearby Directors") { discovery.start() }
          ForEach(discovery.routes.sorted(by: { $0.key < $1.key }), id: \.key) { entry in
            Button(entry.key) { route = entry.value }
          }
          if !discovery.status.isEmpty { Text(discovery.status).font(.footnote) }
          TextField("Mac address (optional)", text: $route).autocorrectionDisabled()
            .textInputAutocapitalization(.never)
        }
        Button("Pair with Director") {
          do {
            try station.pair(invitation, route: route, name: name)
            dismiss()
          } catch { self.error = String(describing: error) }
        }.disabled(invitation.isEmpty || !Operator.validName(name))
        if station.pairing != nil {
          Button("Reconnect to saved Director") {
            do {
              try station.reconnect(route: route)
              dismiss()
            } catch { self.error = String(describing: error) }
          }
        }
        if !error.isEmpty { Text(error) }
      }.scrollContentBackground(.hidden).background {
        if tablet { TabletConsoleBackdrop().ignoresSafeArea() } else { OperatorBackdrop() }
      }.preferredColorScheme(.dark)
        .onDisappear { discovery.stop() }.navigationTitle("Connection").toolbar {
        Button("Done") { dismiss() }
      }
      .sheet(isPresented: $scan) {
        Scanner {
          invitation = $0
          scan = false
        }
      }
    }
  }
}
struct Scanner: UIViewControllerRepresentable {
  let found: (String) -> Void
  class Coordinator: NSObject, DataScannerViewControllerDelegate {
    let found: (String) -> Void
    init(_ found: @escaping (String) -> Void) { self.found = found }
    func dataScanner(
      _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for case .barcode(let barcode) in addedItems {
        if let text = barcode.payloadStringValue {
          dataScanner.stopScanning()
          found(text)
          return
        }
      }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(found) }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
    vc.delegate = context.coordinator
    return vc
  }
  func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
    if !vc.isScanning { try? vc.startScanning() }
  }
}

@MainActor
final class Discovery: NSObject, ObservableObject, @preconcurrency NetServiceBrowserDelegate,
  @preconcurrency NetServiceDelegate
{
  @Published var routes = [String: String]()
  @Published var status = ""
  private let browser = NetServiceBrowser()
  private var services = [String: NetService]()
  func start() {
    stop()
    routes = [:]
    status = "Searching the local network…"
    browser.delegate = self
    browser.searchForServices(ofType: "_tallycam._tcp.", inDomain: "local.")
  }
  func stop() {
    browser.stop()
    for service in services.values { service.stop() }
    services.removeAll()
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool
  ) {
    services[service.name] = service
    service.delegate = self
    service.resolve(withTimeout: 4)
  }
  func netServiceDidResolveAddress(_ sender: NetService) {
    if let host = sender.hostName {
      routes[sender.name] = host + ":" + String(sender.port)
      status = ""
    }
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool
  ) {
    routes[service.name] = nil
    services[service.name] = nil
  }
  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    status =
      "Discovery unavailable. Check Local Network access in Settings or enter the Mac address."
  }
}
