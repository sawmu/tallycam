import DirectorHost
import SwiftUI
import TallyProtocol

@main struct TallyCamApp: App {
  private let director: Result<Director, Error>
  init() {
    #if DEBUG
      let environment = ProcessInfo.processInfo.environment
      let testURL = environment["TALLYCAM_UI_TEST_DATABASE"].map { URL(fileURLWithPath: $0) }
      let hostedTest = environment["XCTestConfigurationFilePath"] != nil
      let url =
        testURL
        ?? (hostedTest
          ? FileManager.default.temporaryDirectory.appendingPathComponent(wireID() + "/host.sqlite")
          : Director.defaultDatabase)
    #else
      let url = Director.defaultDatabase
    #endif
    director = Result { try Director(database: url) }
  }
  var body: some Scene {
    Window("TallyCam Director", id: "director") {
      switch director {
      case .success(let host): Console(host: host)
      case .failure(let error):
        ContentUnavailableView(
          "Cannot open the session", systemImage: "externaldrive.badge.exclamationmark",
          description: Text(String(describing: error))
        ).padding()
      }
    }.defaultSize(width: 1140, height: 760)
  }
}
enum Screen: String, CaseIterable, Identifiable {
  case dashboard = "Director Dashboard"
  case switchers = "Switcher Manager"
  case cameras = "Camera Manager"
  case messages = "Message Centre"
  case devices = "Device Manager"
  case diagnostics = "Network Diagnostics"
  case session = "Session Management"
  var id: Self { self }
  var symbol: String {
    switch self {
    case .dashboard: "rectangle.split.2x2"
    case .switchers: "slider.horizontal.3"
    case .cameras: "video"
    case .messages: "bubble.left.and.bubble.right"
    case .devices: "ipad.and.iphone"
    case .diagnostics: "waveform.path.ecg"
    case .session: "power"
    }
  }
}
extension JSON {
  var key: String { self["id"].string ?? "" }
  var name: String { self["fields"]["name"].string ?? self["name"].string ?? key }
  var version: Int { self["version"].int ?? 0 }
}
private struct CardSurface: ViewModifier {
  @Environment(\.colorScheme) var scheme
  func body(content: Content) -> some View {
    content.background(scheme == .dark ? Color(white: 0.15) : .white.opacity(0.91),
                       in: RoundedRectangle(cornerRadius: 22))
      .shadow(color: .black.opacity(0.045), radius: 10, y: 4)
  }
}

// Nested elliptical strokes give the camera iris a polished, dimensional rim.
private struct IrisArtwork: View {
  var body: some View {
    Canvas { context, size in
      context.translateBy(x: size.width * 0.5, y: size.height * 0.5)
      context.rotate(by: .degrees(-27))
      let width = min(size.width * 0.88, size.height * 1.22)
      let colors: [Color] = [.purple, .indigo, .cyan, .white, .pink, .orange, .pink, .purple]
      for index in 0..<36 {
        let t = CGFloat(index) / 35
        let w = width * (1 - 0.49 * t)
        let h = width * (0.65 - 0.40 * t)
        let rect = CGRect(x: -w / 2, y: -h / 2 + t * 6, width: w, height: h)
        let gradient = GraphicsContext.Shading.conicGradient(Gradient(colors: colors), center: .zero,
                                                             angle: .degrees(95 + t * 95))
        let ring = Path(ellipseIn: rect)
        context.stroke(ring, with: gradient, lineWidth: width * 0.015)
        context.stroke(ring, with: .color(.white.opacity(0.56 * pow(sin(Double(t) * Double.pi), 6))), lineWidth: width * 0.013)
      }
    }.accessibilityHidden(true)
  }
}

struct Panel<Content: View>: View {
  let title: String
  @ViewBuilder var content: Content
  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(.title3.weight(.semibold))
      content
    }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
      .modifier(CardSurface())
  }
}
struct Draft: Identifiable {
  let id = UUID()
  let kind: String
  let row: JSON
}
struct Console: View {
  @ObservedObject var host: Director
  @State var screen: Screen? = .dashboard
  @State var error: String?
  @State var draft: Draft?
  @State var confirm: String?
  @State var action: (() throws -> Void)?
  @State var group = ""
  @State var directorInvite = false
  @State var listenPort = "9845"
  @State var address = ""
  @State var quick = ""
  @State var messageTab = "Compose"
  func perform(_ work: () throws -> Void) {
    do { try work() } catch { self.error = String(describing: error) }
  }
  func ask(_ title: String, _ work: @escaping () throws -> Void) {
    action = work
    confirm = title
  }
  @Environment(\.colorScheme) private var scheme
  private var ink: Color { scheme == .dark ? .white : .black }
  private var paper: Color { scheme == .dark ? Color(white: 0.10) : Color(red: 0.969, green: 0.961, blue: 0.969) }

  private func destination(_ section: Screen, title: String? = nil) -> some View {
    Button { screen = section } label: {
      HStack(spacing: 7) {
        Image(systemName: section.symbol)
        if let title { Text(title).fontWeight(.medium) }
      }.padding(.horizontal, title == nil ? 0 : 14)
        .frame(width: title == nil ? 36 : nil, height: 36)
        .foregroundStyle(screen == section ? paper : ink)
        .background(screen == section ? ink : (scheme == .dark ? Color(white: 0.20) : .white), in: Capsule())
        .contentShape(Capsule())
    }.buttonStyle(.plain).help(section.rawValue).accessibilityLabel(section.rawValue)
      .accessibilityAddTraits(screen == section ? .isSelected : [])
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(spacing: 7) {
        Image(nsImage: NSApplication.shared.applicationIconImage)
          .resizable().scaledToFit().frame(width: 34, height: 34).accessibilityHidden(true)
        Text("TallyCam").font(.system(size: 21, weight: .semibold, design: .rounded)).padding(.trailing, 16)
        destination(.dashboard, title: "Dashboard")
        destination(.cameras, title: "Cameras")
        destination(.messages, title: "Talkback")
        destination(.devices, title: "Devices")
        Spacer()
        destination(.session, title: host.status)
      }
      HStack(alignment: .top, spacing: 22) {
        VStack(spacing: 12) {
          destination(.switchers)
          destination(.diagnostics)
        }.padding(.top, 4)
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            HStack {
              Text((screen ?? .dashboard).rawValue).font(.system(size: 31, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
              Spacer()
              if screen == .messages {
                Picker("Message view", selection: $messageTab) {
                  ForEach(["Compose", "History", "Presets"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 250)
              }
              if screen == .dashboard {
                Picker("Camera group", selection: $group) {
                  Text("All cameras").tag("")
                  ForEach(host.rows("group"), id: \.key) { Text($0.name).tag($0.key) }
                }.labelsHidden().help("Filter the dashboard and quick talkback by camera group")
                Button { add("camera") } label: {
                  Label("Add camera", systemImage: "plus").font(.callout.bold())
                    .foregroundStyle(paper).padding(.horizontal, 14).padding(.vertical, 8)
                    .background(ink, in: Capsule())
                }.buttonStyle(.plain)
              }
            }
          switch screen ?? .dashboard {
          case .dashboard: dashboard
          case .switchers: resources("switcher", "Switchers")
          case .cameras:
            resources("camera", "Cameras")
            resources("group", "Camera groups")
            assignments
          case .messages:
            switch messageTab {
            case "History": history
            case "Presets": resources("preset", "Talkback presets")
            default:
              Composer(host: host, onError: { error = $0 })
              deliveryFeed(recent: true)
            }
          case .devices: devices
          case .diagnostics: diagnostics
          case .session: session
          }
          }.padding(.horizontal, 6).padding(.bottom, 22)
        }
      }
    }.padding(22).frame(minWidth: 830, minHeight: 550)
      .background(paper.ignoresSafeArea())
      .onAppear {
        listenPort = String(host.preferredPort)
        address = host.address ?? Director.addresses.first ?? ""
      }
      .sheet(item: $draft) { Editor(host: host, draft: $0) }
      .alert(
        "Director action failed",
        isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
      ) {
        Button("OK") {}
      } message: {
        Text(error ?? "")
      }
      .confirmationDialog(
        confirm ?? "",
        isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
        titleVisibility: .visible
      ) {
        Button("Confirm", role: .destructive) { if let action { perform(action) } }
        Button("Cancel", role: .cancel) {}
      }
  }
  func add(_ kind: String) { draft = Draft(kind: kind, row: .null) }
  func label(_ kind: String, _ key: String?) -> String {
    guard let key else { return "Unassigned" }
    let item = host.row(kind, key)
    return item == .null ? "Unavailable" : item.name
  }
  @ViewBuilder func resources(_ kind: String, _ title: String) -> some View {
    Panel(title) {
      Button("Add " + kind) { add(kind) }
      ForEach(host.rows(kind), id: \.key) { r in
        Divider()
        HStack {
          VStack(alignment: .leading, spacing: 4) {
            Text(r.name).font(.headline)
            switch kind {
            case "switcher":
              Text(
                (r["fields"]["profile"].string ?? "") + " · "
                  + (host.row("switcherHealth", r.key)["reason"].string ?? "disconnected"))
              if let state = host.observations[r.key], let sample = state.sample {
                Text(sample.build + " · " + String(sample.inputs.count) + " inputs")
                  .foregroundStyle(.secondary)
              }
            case "camera": Text(source(r)).foregroundStyle(.secondary)
            case "group":
              Text(
                r["fields"]["cameraIds"].items.map { label("camera", $0.string) }.joined(
                  separator: ", ")
              ).foregroundStyle(.secondary)
            case "preset": Text(r["fields"]["text"].string ?? "").foregroundStyle(.secondary)
            default: EmptyView()
            }
          }
          Spacer()
          Button("Edit") { draft = Draft(kind: kind, row: r) }.accessibilityLabel("Edit " + r.name)
          Button(role: .destructive) {
            ask("Delete " + r.name + "?") {
              try host.write(kind, id: r.key, version: r.version, fields: nil)
            }
          } label: {
            Image(systemName: "trash")
          }.accessibilityLabel("Delete " + r.name)
        }
      }
    }
  }
  func source(_ camera: JSON) -> String {
    let s = camera["fields"]["source"]
    guard let sid = s["switcherId"].string, let input = s["inputId"].string else {
      return "Messaging only"
    }
    return label("switcher", sid) + " / "
      + (host.observations[sid]?.sample?.inputs[input]?.name ?? input)
  }
  var dashboard: some View {
    let members = host.row("group", group)["fields"]["cameraIds"].items
    let cameras = host.rows("camera").filter { group.isEmpty || members.contains(.text($0.key)) }
    let devices = host.rows("device").filter { $0.key != host.id }
    return HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 12) {
          busCard("program", cameras: cameras)
          busCard("preview", cameras: cameras)
        }
        monitor(cameras)
      }.frame(maxWidth: .infinity)
      sessionColumn(devices).frame(minWidth: 218, idealWidth: 248, maxWidth: 262)
    }
  }

  private func busCard(_ state: String, cameras: [JSON]) -> some View {
    let active = cameras.filter { host.row("cameraState", $0.key)["state"].string == state }
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label {
          Text(state.capitalized).font(.headline)
        } icon: {
          Image(systemName: state == "program" ? "record.circle.fill" : "eye.fill")
            .foregroundStyle(tallyColor(state))
        }
        Spacer()
        if state == "program" { IrisArtwork().frame(width: 50, height: 32) }
      }.frame(height: 32)
      Text(active.isEmpty ? "No tally" : active.map(\.name).joined(separator: ", "))
        .font(.system(size: 24, weight: .bold, design: .rounded))
        .fixedSize(horizontal: false, vertical: true)
      if active.count == 1, let camera = active.first {
        Text(source(camera)).font(.callout).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }.padding(16).frame(maxWidth: .infinity, minHeight: 130, maxHeight: .infinity, alignment: .topLeading)
      .modifier(CardSurface())
  }

  private func monitor(_ cameras: [JSON]) -> some View {
    Panel("Camera monitor") {
      if cameras.isEmpty {
        Text("No cameras in this view").foregroundStyle(.secondary).padding(.vertical, 16)
      }
      let states = Dictionary(grouping: cameras) { host.row("cameraState", $0.key)["state"].string ?? "unknown" }
      if !cameras.isEmpty {
        let summary = ["program", "preview", "standby", "amber", "unknown", "messagingOnly"].compactMap { state in
          states[state].map { "\($0.count) " + (state == "messagingOnly" ? "messaging only" : state) }
        }
        Text(summary.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
      }
      Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
        ForEach(cameras, id: \.key) { c in
          let state = host.row("cameraState", c.key)["state"].string ?? "unknown"
          let assigned = host.rows("assignment").filter { $0["fields"]["cameraId"].string == c.key }
          let online = assigned.filter { host.row("device", $0.key)["online"] == true }.count
          Divider().gridCellUnsizedAxes(.horizontal)
          GridRow {
            VStack(alignment: .leading, spacing: 3) {
              Text(c.name).font(.headline)
              Text(source(c)).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Label("\(online)/\(assigned.count)", systemImage: "ipad.and.iphone")
              .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              .accessibilityLabel("\(online) of \(assigned.count) devices online")
              .help("Connected devices / assigned devices")
            HStack(spacing: 5) {
              Circle().fill(tallyColor(state)).frame(width: 7, height: 7)
              Text(state == "messagingOnly" ? "Messaging only" : state.capitalized).font(.caption.bold())
            }
          }
        }
      }
    }
  }

  private func sessionColumn(_ devices: [JSON]) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      Button { screen = .session } label: {
        VStack(alignment: .leading, spacing: 24) {
          HStack { Text("Production session").font(.headline); Spacer(); Image(systemName: "arrow.up.right") }
          Text(host.status).font(.system(size: 26, weight: .bold, design: .rounded))
          Label("\(devices.filter { $0["online"] == true }.count) of \(devices.count) devices online", systemImage: "ipad.and.iphone")
            .font(.callout)
        }.padding(19).foregroundStyle(.black)
          .background(LinearGradient(colors: [Color(red: 1, green: 0.87, blue: 0.78),
                                               Color(red: 0.96, green: 0.75, blue: 0.84),
                                               Color(red: 0.75, green: 0.78, blue: 0.98)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing),
                      in: RoundedRectangle(cornerRadius: 18))
      }.buttonStyle(.plain).help("Open Session Management")
      Panel("Quick talkback") {
        Picker("Preset", selection: $quick) {
          Text("Choose preset").tag("")
          ForEach(host.rows("preset"), id: \.key) { Text($0.name).tag($0.key) }
        }
        Button(group.isEmpty ? "Send to all paired devices (\(host.pairedDeviceIDs.count))" : "Send to group") {
          perform {
            try host.send(
              target: group.isEmpty ? host.pairedDeviceTarget() : ["kind": "group", "groupId": .text(group)],
              text: "", preset: quick)
          }
        }.disabled(!host.running || quick.isEmpty || (group.isEmpty && host.pairedDeviceIDs.isEmpty))
        if !host.running {
          Button("Open session settings") { screen = .session }.buttonStyle(.link)
        }
      }
      Panel("Recent talkback") {
        if host.history.isEmpty {
          Text("No messages yet").foregroundStyle(.secondary)
        } else {
          ForEach(host.history.sorted { ($0["time"].string ?? "") > ($1["time"].string ?? "") }.prefix(3), id: \.key) { message in
            Text(message["text"].string ?? "").lineLimit(2)
          }
          Button("Open history") { messageTab = "History"; screen = .messages }
        }
      }
    }
  }
  func tallyColor(_ state: String) -> Color {
    switch state {
    case "program": .red
    case "preview": .green
    case "amber": .orange
    default: .primary
    }
  }
  var assignments: some View {
    Panel("Operator assignments") {
      let devices = host.rows("device").filter { $0.key != host.id }
      if devices.isEmpty {
        Text("Pair a device in Device Manager to assign it to a camera.").foregroundStyle(
          .secondary)
      }
      ForEach(devices, id: \.key) { dev in
        let assignment = host.row("assignment", dev.key)
        Picker(
          dev.name,
          selection: Binding(
            get: { assignment["fields"]["cameraId"].string ?? "" },
            set: { choice in
              perform {
                try host.write(
                  "assignment", id: dev.key, version: assignment.version,
                  fields: ["cameraId": choice.isEmpty ? .null : .text(choice)])
              }
            })
        ) {
          Text("Unassigned").tag("")
          ForEach(host.rows("camera"), id: \.key) { Text($0.name).tag($0.key) }
        }
      }
    }
  }
}
