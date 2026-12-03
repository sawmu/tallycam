import SwiftUI
import TallyProtocol

let consoleTint = Color(red: 0.74, green: 0.80, blue: 1)
private let consoleBase = Color(red: 0.055, green: 0.064, blue: 0.09)

private enum Desk: String, CaseIterable {
  case cameras = "Cameras", talkback = "Talkback", devices = "Devices", switchers = "Switchers", diagnostics = "Diagnostics"
  var icon: String {
    switch self {
    case .cameras: "video"
    case .talkback: "waveform"
    case .devices: "ipad.and.iphone"
    case .switchers: "slider.horizontal.3"
    case .diagnostics: "antenna.radiowaves.left.and.right"
    }
  }
}

extension View {
  @ViewBuilder func directorGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
    if #available(iOS 26, *) {
      glassEffect(.regular.interactive(interactive), in: shape)
    } else {
      background(.thinMaterial, in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.12)) }
    }
  }

  @ViewBuilder func directorButton(prominent: Bool = false) -> some View {
    if #available(iOS 26, *) {
      if prominent {
        buttonStyle(.glassProminent).buttonBorderShape(.capsule)
      } else {
        buttonStyle(.glass).buttonBorderShape(.capsule)
      }
    } else {
      if prominent {
        buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
      } else {
        buttonStyle(.bordered).buttonBorderShape(.capsule)
      }
    }
  }

  func deskPanel() -> some View {
    padding(20).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 20))
      .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.09)) }
  }
}

struct TabletConsoleBackdrop: View {
  var body: some View {
    ZStack {
      consoleBase
      RadialGradient(colors: [Color(red: 0.21, green: 0.26, blue: 0.44), .clear],
                     center: .topLeading, startRadius: 0, endRadius: 760)
      RadialGradient(colors: [Color(red: 0.10, green: 0.24, blue: 0.27), .clear],
                     center: .bottomTrailing, startRadius: 0, endRadius: 630)
    }
  }

}

struct TabletConsoleBrand: View {
  let mode: String

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "video.fill").foregroundStyle(consoleTint)
        .frame(width: 36, height: 36).background(consoleTint.opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
      VStack(alignment: .leading, spacing: 1) {
        Text("TallyCam").font(.headline.bold())
        Text(mode).font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}

struct TabletDirector: View {
  @ObservedObject var station: Operator
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var cueNames = [String: String]()
  @State private var sentOrder = [String]()
  @State private var desk: Desk = .cameras
  @State private var connectionSettings = false
  @State private var edit: CameraEdit?
  @State private var text = ""
  @State private var recipient = "paired"
  @State private var preset = ""
  @FocusState private var writing: Bool

  init(station: Operator, initialSection: String = "Cameras") {
    self.station = station
    _desk = State(initialValue: Desk(rawValue: initialSection) ?? .cameras)
  }
  private func name(_ row: JSON) -> String {
    row["fields"]["name"].string ?? row["name"].string ?? row.tabletID
  }
  private func label(_ kind: String, _ id: String?) -> String {
    station.records(kind).first { $0.tabletID == id }.map(name) ?? (id ?? "Unassigned")
  }
  private var peers: [JSON] {
    station.records("device").filter { $0.tabletID != station.pairing?.hostId && $0.tabletID != station.pairing?.device }
  }
  var body: some View {
    GeometryReader { geo in
      let split = geo.size.width >= 1050 && !typeSize.isAccessibilitySize
      VStack(alignment: .leading, spacing: 0) {
        header
        ScrollView {
          VStack(alignment: .leading, spacing: 20) {
            ViewThatFits(in: .horizontal) {
              HStack { pageTitle; Spacer(minLength: 12); connection }
              VStack(alignment: .leading, spacing: 8) { pageTitle; connection }
            }
            if station.directorReady {
              switch desk {
              case .cameras: cameras
              case .talkback:
                if split {
                  HStack(alignment: .top, spacing: 16) {
                    composer.frame(maxWidth: .infinity)
                    activity.frame(width: min(350, geo.size.width * 0.29))
                  }
                } else { composer; activity }
              case .devices: devices
              case .switchers: switchers
              case .diagnostics: diagnostics
              }
            } else {
              ContentUnavailableView {
                Label("Connecting to Mac Director", systemImage: "link")
              } description: {
                Text(station.status)
              } actions: {
                Button("Connection settings") { connectionSettings = true }.directorButton()
              }
            }
            if !station.detail.isEmpty {
              Label(station.detail, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
            }
          }.padding(geo.size.width >= 800 ? 28 : 16).frame(maxWidth: 1420, alignment: .leading)
            .frame(maxWidth: .infinity)
        }.scrollDismissesKeyboard(.interactively).id(desk)
      }.background { TabletConsoleBackdrop().ignoresSafeArea() }
    }.preferredColorScheme(.dark).tint(consoleTint)
      .sheet(isPresented: $connectionSettings) { PairForm(station: station, tablet: true) }
      .sheet(item: $edit) { item in
        CameraForm(item: item, switchers: station.records("switcher")) { fields in
          write("camera", id: item.id, version: item.version, fields: fields)
        }
      }.onChange(of: station.directorReady) { _, ready in if !ready { edit = nil; writing = false } }
  }
  private var pageTitle: some View { Text(desk.rawValue).font(.largeTitle.bold()) }
  private var connection: some View {
    Button { connectionSettings = true } label: {
      Label(station.status, systemImage: station.directorReady ? "link" : "link.badge.plus")
      .font(.caption.weight(.semibold)).foregroundStyle(station.directorReady ? consoleTint : .secondary)
      .padding(.horizontal, 12).padding(.vertical, 7).directorGlass(in: Capsule())
    }.buttonStyle(.plain).accessibilityHint("Open connection settings")
  }
  private var modeButton: some View {
    Button { station.chooseMode("operator") } label: { Label("Operator mode", systemImage: "arrow.left.arrow.right") }
  }
  private var header: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 16) {
        TabletConsoleBrand(mode: "Director")
        Spacer(minLength: 0)
        HStack(spacing: 4) {
          ForEach(Desk.allCases, id: \.self) { item in
            Button { select(item) } label: {
              Label(item.rawValue, systemImage: item.icon)
                .font(.subheadline.weight(item == desk ? .semibold : .medium))
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(item == desk ? consoleTint.opacity(0.22) : .clear, in: Capsule())
            }.buttonStyle(.plain)
              .foregroundStyle(item == desk ? consoleTint : .primary)
              .accessibilityAddTraits(item == desk ? .isSelected : [])
          }
        }.padding(4).directorGlass(in: Capsule()).fixedSize(horizontal: true, vertical: false)
        Spacer(minLength: 0)
        modeButton.font(.subheadline).directorButton()
      }
      HStack(spacing: 12) {
        TabletConsoleBrand(mode: "Director")
        Spacer(minLength: 0)
        Menu {
          ForEach(Desk.allCases, id: \.self) { item in
            Button { select(item) } label: {
              Label(item.rawValue, systemImage: item == desk ? "checkmark" : item.icon)
            }
          }
          Divider()
          modeButton
        } label: {
          Label(desk.rawValue, systemImage: "chevron.down").font(.headline)
            .padding(12).directorGlass(in: Capsule(), interactive: true)
        }.accessibilityLabel("Director navigation, " + desk.rawValue)
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 10)
    .frame(maxWidth: 1420)
    .frame(maxWidth: .infinity)
  }

  private func select(_ item: Desk) {
    writing = false
    desk = item
  }

  private var cameras: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Camera roster").font(.headline); Spacer()
        Button { edit = CameraEdit(.null) } label: { Label("Add camera", systemImage: "plus") }
          .directorButton()
      }
      if station.records("camera").isEmpty { empty("No cameras", "video.slash", "Add a camera to monitor its tally.") }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 14)], alignment: .leading, spacing: 14) {
        ForEach(station.records("camera"), id: \.tabletID) { row in
          let state = station.client?.tally(row.tabletID).rawValue ?? "unknown"
          let color: Color = state == "program" ? .red : state == "preview" ? .green : state == "amber" ? .orange : consoleTint
          Button { edit = CameraEdit(row) } label: {
            VStack(alignment: .leading, spacing: 18) {
              HStack { Label(name(row), systemImage: "video.fill").font(.headline); Spacer(); Image(systemName: "slider.horizontal.3").font(.caption) }
              Label(state == "program" ? "LIVE" : state == "messagingOnly" ? "Talkback only" : state.uppercased(),
                    systemImage: state == "program" ? "record.circle" : "circle.fill")
                .font(.title2.bold()).foregroundStyle(color)
              Text(source(row)).font(.caption).foregroundStyle(.secondary)
            }.deskPanel().background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
          }.buttonStyle(.plain)
        }
      }
    }
  }

  private var recipientName: String {
    if recipient == "paired" { return "All paired devices (\(peers.count))" }
    let parts = recipient.split(separator: "/")
    return parts.count == 2 ? label(String(parts[0]), String(parts[1])) : "All assigned cameras"
  }
  private var target: JSON? {
    if recipient == "paired" {
      return peers.isEmpty ? nil : ["kind": "devices", "deviceIds": .array(peers.map { .text($0.tabletID) })]
    }
    if recipient == "assigned" { return ["kind": "all"] }
    let parts = recipient.split(separator: "/").map(String.init)
    guard parts.count == 2, station.records(parts[0]).contains(where: { $0.tabletID == parts[1] }) else { return nil }
    switch parts[0] {
    case "group": return ["kind": "group", "groupId": .text(parts[1])]
    case "device": return ["kind": "devices", "deviceIds": [.text(parts[1])]]
    default: return ["kind": "cameras", "cameraIds": [.text(parts[1])]]
    }
  }
  private var presets: [JSON] { station.records("preset") }
  private var cue: String { preset.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : presets.first { $0.tabletID == preset }?["fields"]["text"].string ?? "" }
  private var composer: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("New cue", systemImage: "waveform").font(.title2.bold())
      Menu {
        Button("All paired devices (\(peers.count))") { recipient = "paired" }
        Button("All assigned cameras") { recipient = "assigned" }
        ForEach(["camera", "group", "device"], id: \.self) { kind in
          Section(kind.capitalized) {
            ForEach(station.records(kind), id: \.tabletID) { r in
              Button(name(r)) { recipient = kind + "/" + r.tabletID }
            }
          }
        }
      } label: {
        HStack { Image(systemName: "person.2.fill"); Text(recipientName); Spacer(); Image(systemName: "chevron.down") }
          .font(.subheadline.weight(.semibold)).padding(14).directorGlass(in: Capsule(), interactive: true)
      }.accessibilityLabel("Recipients, " + recipientName)
      if !presets.isEmpty {
        Text("Quick cues").font(.headline)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
          ForEach(presets, id: \.tabletID) { row in
            Button {
              preset = preset == row.tabletID ? "" : row.tabletID; writing = false
            } label: {
              Text(name(row)).font(.caption.weight(.semibold)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(preset == row.tabletID ? consoleBase : .primary)
                .background(preset == row.tabletID ? consoleTint : .white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).accessibilityAddTraits(preset == row.tabletID ? .isSelected : [])
          }
        }
      }
      Divider()
      HStack {
        Text(preset.isEmpty ? "Custom message" : "Selected cue").font(.headline)
        Spacer()
        if !preset.isEmpty { Button("Write instead") { preset = ""; writing = true }.font(.subheadline) }
      }
      if preset.isEmpty {
        TextField("Write a cue for the crew…", text: $text, axis: .vertical)
          .lineLimit(2...5).focused($writing)
          .padding(14).background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
      } else { Text(cue).frame(maxWidth: .infinity, alignment: .leading).padding(14).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12)) }
      Button {
        guard let target, !cue.isEmpty else { return }
        let mid = wireID()
        cueNames[mid] = cue; sentOrder.insert(mid, at: 0)
        var p: [String: JSON] = ["messageId": .text(mid), "target": target]
        if preset.isEmpty { p["text"] = .text(cue) } else { p["presetId"] = .text(preset) }
        station.command("talk.send", .object(p)); writing = false
      } label: { Label("Send cue", systemImage: "paperplane.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 36) }
        .directorButton(prominent: true).foregroundStyle(consoleBase)
        .disabled(target == nil || cue.isEmpty || cue.utf8.count > 2048 || !station.directorReady)
    }.deskPanel()
  }

  private var activity: some View {
    let grouped = Dictionary(grouping: station.records("delivery")) { $0["messageId"].string ?? "" }
    let ids = sentOrder.filter { grouped[$0] != nil } + grouped.keys.filter { !sentOrder.contains($0) }.sorted()
    return VStack(alignment: .leading, spacing: 16) {
      VStack(alignment: .leading, spacing: 16) {
        Label("Delivery status", systemImage: "checkmark.circle").font(.headline)
        if ids.isEmpty { Text("Sent cues and recipient updates appear here.").foregroundStyle(.secondary).font(.subheadline) }
        ForEach(ids, id: \.self) { id in
          Divider()
          Text(cueNames[id] ?? station.client?.inbox[id]?["text"].string ?? "Cue " + String(id.prefix(8))).font(.headline)
          ForEach(grouped[id] ?? [], id: \.tabletID) { row in
            let state = row["state"].string ?? "unknown"
            ViewThatFits(in: .horizontal) {
              HStack { Text(label("device", row["recipientId"].string)); Spacer(); receipt(state) }
              VStack(alignment: .leading) { Text(label("device", row["recipientId"].string)); receipt(state) }
            }.font(.subheadline)
          }
        }
      }.deskPanel()
      if !station.messages.isEmpty {
        VStack(alignment: .leading, spacing: 12) {
          Label("Crew inbox", systemImage: "bubble.left.and.bubble.right").font(.headline)
          ForEach(station.messages, id: \.self) { id in
            Divider()
            let offer = station.client?.inbox[id]
            Text(label("device", offer?["senderId"].string)).font(.caption).foregroundStyle(.secondary)
            Text(offer?["text"].string ?? "")
            let acknowledged = station.client?.receiptStates[id] == "acknowledged"
            Button(acknowledged ? "Acknowledged" : "Acknowledge reply") { station.mark(id, seen: false) }
              .directorButton().disabled(acknowledged)
          }
        }.deskPanel()
      }
    }
  }
  private func receipt(_ state: String) -> some View {
    Text(state.capitalized).font(.caption.bold()).foregroundStyle(state == "failed" ? Color.orange : consoleTint)
      .padding(.horizontal, 8).padding(.vertical, 4).background(.white.opacity(0.07), in: Capsule())
  }

  @ViewBuilder private var devices: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Pair a phone", systemImage: "qrcode").font(.title3.bold())
      if station.supportsPhonePairing {
        Text("On the phone, open pairing and tap Scan pairing QR. Keep both devices on the production network.")
          .foregroundStyle(.secondary)
        if let invitation = station.phoneInvitation {
          PhoneInvitationCode(invitation: invitation)
          Text("Valid for one operator for two minutes. Create a new code for each phone.")
            .font(.footnote).foregroundStyle(.secondary)
        }
        Button { station.invitePhone() } label: {
          Label(station.phoneInviteRequest != nil ? "Creating code…" :
                  (station.phoneInvitation == nil ? "Create pairing QR" : "Create another code"),
                systemImage: "qrcode.viewfinder")
        }.directorButton(prominent: true).disabled(station.phoneInviteRequest != nil)
      } else {
        Text("Update TallyCam Director on the Mac to create pairing codes from this iPad.")
          .foregroundStyle(.secondary)
      }
    }.deskPanel().onDisappear { station.clearPhoneInvitation() }
    ForEach(station.records("device"), id: \.tabletID) { d in
      let a = station.client?.records["assignment/" + d.tabletID] ?? .null
      VStack(alignment: .leading, spacing: 12) {
        HStack { Label(name(d), systemImage: d.tabletID == station.pairing?.hostId ? "desktopcomputer" : "ipad.and.iphone").font(.headline); Spacer(); receipt(d["online"] == true ? "online" : "offline") }
        Text((d["role"].string ?? "").capitalized).font(.subheadline).foregroundStyle(.secondary)
        if d.tabletID != station.pairing?.hostId {
          Divider()
          LabeledContent("Camera") {
            Picker("Assigned camera", selection: Binding(get: { a["fields"]["cameraId"].string ?? "" }, set: { choice in
              write("assignment", id: d.tabletID, version: a["version"].int ?? 0, fields: ["cameraId": choice.isEmpty ? .null : .text(choice)])
            })) {
              Text("Unassigned").tag("")
              ForEach(station.records("camera"), id: \.tabletID) { c in Text(name(c)).tag(c.tabletID) }
            }.labelsHidden()
          }
        }
      }.deskPanel()
    }
  }
  @ViewBuilder private var switchers: some View {
    if station.records("switcher").isEmpty { empty("No switchers", "slider.horizontal.3", "Connect a switcher on the Mac Director.") }
    ForEach(station.records("switcher"), id: \.tabletID) { row in
      VStack(alignment: .leading, spacing: 12) {
        Label(name(row), systemImage: "slider.horizontal.3").font(.title3.bold())
        Text(row["fields"]["profile"].string ?? "").foregroundStyle(.secondary)
        LabeledContent("Signal", value: station.client?.records["switcherHealth/" + row.tabletID]?["reason"].string ?? "Unknown")
        ForEach(station.records("camera").filter { $0["fields"]["source"]["switcherId"].string == row.tabletID }, id: \.tabletID) { c in
          Divider(); LabeledContent(name(c), value: "Input " + (c["fields"]["source"]["inputId"].string ?? "—"))
        }
      }.deskPanel()
    }
  }
  private var diagnostics: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("Mac connection", systemImage: "network").font(.title3.bold())
      LabeledContent("Host address", value: station.pairing?.addresses.first ?? "Unavailable")
      Divider(); LabeledContent("Session", value: station.status)
      Divider(); LabeledContent("Round-trip latency", value: station.latency.map { "\($0) ms" } ?? "Awaiting heartbeat")
      Divider(); LabeledContent("Online devices", value: String(station.records("device").filter { $0["online"] == true }.count))
    }.deskPanel()
  }
  private func empty(_ title: String, _ icon: String, _ detail: String) -> some View {
    ContentUnavailableView(title, systemImage: icon, description: Text(detail)).deskPanel()
  }
  private func source(_ row: JSON) -> String {
    let s = row["fields"]["source"]
    return s == .null ? "Messaging only" : label("switcher", s["switcherId"].string) + " · Input " + (s["inputId"].string ?? "")
  }
  private func write(_ kind: String, id: String, version: Int, fields: JSON?) {
    var p: [String: JSON] = ["kind": .text(kind), "resourceId": .text(id), "expectedVersion": .number(version),
      "operation": fields == nil ? "delete" : version == 0 ? "create" : "update"]
    p["fields"] = fields
    station.command("resource.write", .object(p))
  }
}
extension JSON { fileprivate var tabletID: String { self["id"].string ?? "" } }
private struct CameraEdit: Identifiable {
  let id: String, version: Int, fields: JSON
  init(_ row: JSON) {
    id = row["id"].string ?? wireID()
    version = row["version"].int ?? 0
    fields = row["fields"]
  }
}
private struct CameraForm: View {
  let item: CameraEdit, switchers: [JSON], save: (JSON?) -> Void
  @Environment(\.dismiss) var dismiss
  @State var name: String
  @State var sid: String
  @State var input: String
  @State var removing = false
  init(item: CameraEdit, switchers: [JSON], save: @escaping (JSON?) -> Void) {
    self.item = item
    self.switchers = switchers
    self.save = save
    _name = State(initialValue: item.fields["name"].string ?? "")
    _sid = State(initialValue: item.fields["source"]["switcherId"].string ?? "")
    _input = State(initialValue: item.fields["source"]["inputId"].string ?? "")
  }
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          Label("Camera identity", systemImage: "video").font(.headline)
          TextField("Camera name", text: $name).textFieldStyle(.roundedBorder)
          Divider()
          Label("Signal source", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
          Picker("Switcher", selection: $sid) {
            Text("Messaging only").tag("")
            ForEach(switchers, id: \.tabletID) { r in
              Text(r["fields"]["name"].string ?? r.tabletID).tag(r.tabletID)
            }
          }.pickerStyle(.menu)
          if !sid.isEmpty { TextField("Input ID", text: $input).textFieldStyle(.roundedBorder) }
          if item.version > 0 {
            Divider()
            Button("Delete camera", role: .destructive) { removing = true }
          }
        }.deskPanel().padding(20)
      }.background(consoleBase.ignoresSafeArea()).preferredColorScheme(.dark).tint(consoleTint)
        .navigationTitle(item.version == 0 ? "Add camera" : "Edit camera")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save camera") {
              save(["name": .text(name),
                    "source": sid.isEmpty ? .null : ["switcherId": .text(sid), "inputId": .text(input)]])
              dismiss()
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 128 ||
              (!sid.isEmpty && (input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || input.count > 128)))
          }
        }
      .confirmationDialog("Delete this camera?", isPresented: $removing) {
        Button("Delete camera", role: .destructive) {
          save(nil)
          dismiss()
        }
      }
    }
  }
}


private struct PhoneInvitationCode: View {
  let invitation: String
  @State private var image: CGImage?

  var body: some View {
    Group {
      if let image {
        Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit()
          .frame(maxWidth: 360).accessibilityLabel("Operator pairing QR code").accessibilityHidden(false)
      } else {
        Text("Preparing QR code…")
      }
    }.task(id: invitation) { image = InvitationQR.image(invitation) }
  }
}
