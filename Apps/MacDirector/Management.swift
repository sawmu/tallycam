import CoreImage.CIFilterBuiltins
import DirectorHost
import SwiftUI
import SwitcherAdapters
import TallyProtocol

extension Console {
  var session: some View {
    Panel("Production session") {
      LabeledContent("Status", value: host.status)
      LabeledContent("Session ID", value: host.session).textSelection(.enabled)
      Picker("Production LAN address", selection: $address) {
        Text("Choose local address").tag("")
        ForEach(Director.addresses, id: \.self) { Text($0).tag($0) }
      }.disabled(host.busy)
      TextField("Listener port", text: $listenPort).frame(maxWidth: 260).disabled(host.busy)
      if host.busy {
        Button("End session", role: .destructive) {
          ask("End this session and close outstanding deliveries?") { try host.stop() }
        }
      } else {
        if host.recoverable {
          Text("The previous session is available. Paired devices can reconnect and resynchronise.")
        }
        Button(host.recoverable ? "Resume session" : "Start session") {
          perform {
            guard let port = UInt16(listenPort), port > 0 else {
              throw InputError("Enter a port from 1 to 65535.")
            }
            try host.start(port: port, address: address)
          }
        }.buttonStyle(.borderedProminent)
      }
    }
  }
  var devices: some View {
    VStack(alignment: .leading, spacing: 18) {
      Panel("Pair a device") {
        Picker("Role", selection: $directorInvite) {
          Text("Operator").tag(false)
          Text("Director").tag(true)
        }.frame(maxWidth: 300)
        Button("Create invitation") { perform { try host.invite(director: directorInvite) } }
          .disabled(!host.running)
        if !host.running {
          Text("Start the session to advertise the Mac and pair devices.").foregroundStyle(
            .secondary)
        }
        if let invitation = host.invitation {
          InvitationView(invitation: invitation)
        }
      }
      Panel("Paired devices") {
        ForEach(host.rows("device"), id: \.key) { dev in
          HStack {
            VStack(alignment: .leading) {
              Text(dev.name).font(.headline)
              Text(dev["online"] == true ? "Online" : "Offline").foregroundStyle(.secondary)
            }
            Spacer()
            if dev.key != host.id {
              Picker(
                "Role",
                selection: Binding(
                  get: { dev["role"].string ?? "operator" },
                  set: { role in
                    ask("Change the role for " + dev.name + " and reconnect this device?") {
                      try host.grant(dev.key, director: role == "director")
                    }
                  })
              ) {
                Text("Operator").tag("operator")
                Text("Director").tag("director")
              }.frame(width: 170)
              Button("Revoke", role: .destructive) {
                ask("Revoke access for " + dev.name + "?") {
                  try host.grant(dev.key, director: false, revoke: true)
                }
              }
            } else {
              Text("Local administrator")
            }
          }
        }
      }
    }
  }
  var diagnostics: some View {
    VStack(alignment: .leading, spacing: 18) {
      Panel("Local server") {
        LabeledContent("Listener", value: host.status)
        if host.running {
          if let ip = host.address {
            Text("wss://\(ip.contains(":") ? "["+ip+"]" : ip):\(host.port)/v1").font(
              .body.monospaced()
            ).textSelection(.enabled)
          }
          LabeledContent("Bonjour", value: "_tallycam._tcp")
        }
        LabeledContent("Host ID", value: host.id).textSelection(.enabled)
        LabeledContent("Epoch", value: host.epoch).textSelection(.enabled)
      }
      Panel("Device connections") {
        let peers = host.rows("device").filter { $0.key != host.id }
        if peers.isEmpty { Text("Waiting for paired devices.").foregroundStyle(.secondary) }
        ForEach(peers, id: \.key) { d in LabeledContent(d.name, value: host.metrics(d.key)) }
        Text(
          "If discovery fails, enter the local server address on the device. Check that both network segments permit the listener port and that Wi-Fi client isolation is off."
        ).foregroundStyle(.secondary)
      }
      Panel("Switcher observations") {
        ForEach(host.rows("switcher"), id: \.key) { switcher in
          let state = host.observations[switcher.key]
          let age =
            state?.observedAt.map {
              String(max(0, AdapterTime.milliseconds - $0)) + " ms since sample"
            } ?? "Awaiting sample"
          LabeledContent(
            switcher.name,
            value: (host.row("switcherHealth", switcher.key)["reason"].string ?? "disconnected")
              + " · " + age)
        }
        Text(
          "For an unknown tally, test the switcher connection and check the selected input. For ATEM, check the Switchers SDK and Ethernet address. For vMix, verify the show profile and Web Controller."
        ).foregroundStyle(.secondary)
      }
    }
  }
  var history: some View { deliveryFeed(recent: false) }

  func deliveryFeed(recent: Bool) -> some View {
    let messages = host.history
    let deliveries = Dictionary(grouping: host.rows("delivery")) { $0["messageId"].string ?? "" }
    return VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label(recent ? "Recent activity" : "Delivery history", systemImage: "clock.arrow.circlepath")
          .font(.headline)
        Spacer()
        if recent && !messages.isEmpty {
          Button("View history") { messageTab = "History" }.buttonStyle(.link)
        }
      }
      if messages.isEmpty {
        Label("Sent cues and crew replies will appear here.", systemImage: "bubble.left.and.bubble.right")
          .foregroundStyle(.secondary).padding(.vertical, 8)
      }
      ForEach(recent ? Array(messages.prefix(3)) : messages, id: \.key) { msg in
        Divider()
        HStack(alignment: .firstTextBaseline) {
          Text(msg["sender"].string ?? "Crew").font(.subheadline.bold())
          Spacer()
          if let stamp = msg["time"].string {
            if let date = try? Date(stamp, strategy: .iso8601.time(includingFractionalSeconds: true)) {
              Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            } else { Text(stamp).font(.caption).foregroundStyle(.secondary) }
          }
        }
        if let parent = msg["parent"].string {
          Label(messages.first { $0.key == parent }?["text"].string ?? "Earlier cue", systemImage: "arrowshape.turn.up.left")
            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        Text(msg["text"].string ?? "").textSelection(.enabled)
        let receipts = deliveries[msg.key] ?? []
        let acknowledged = receipts.filter { $0["state"].string == "acknowledged" }.count
        if !receipts.isEmpty {
          DisclosureGroup {
            ForEach(receipts, id: \.key) { row in
              let state = row["state"].string ?? ""
              HStack {
                Text(label("device", row["recipientId"].string))
                Spacer()
                Text([state.capitalized, row["failure"].string].compactMap { $0 }.joined(separator: " · "))
                  .foregroundStyle(state == "failed" ? Color.red : .secondary)
                if row["recipientId"].string == host.id && ["delivered", "seen"].contains(state) {
                  if state == "delivered" {
                    Button("Mark seen") { perform { try host.mark(msg.key, state: "seen") } }
                  }
                  Button("Acknowledge") { perform { try host.mark(msg.key, state: "acknowledged") } }
                }
              }.padding(.vertical, 3)
            }
          } label: {
            let failures = receipts.filter { $0["state"].string == "failed" }.count
            Text("\(acknowledged) of \(receipts.count) acknowledged" + (failures > 0 ? " · \(failures) failed" : ""))
              .font(.callout).foregroundStyle(failures > 0 ? Color.red : .secondary)
          }
        }
      }
    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
  }
}
struct InputError: Error, CustomStringConvertible {
  let description: String
  init(_ s: String) { description = s }
}
private struct InvitationView: View {
  let invitation: String
  @State private var qr: NSImage?
  var body: some View {
    HStack {
      if let qr {
        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 286, height: 286).padding(
          12
        ).background(.white).accessibilityLabel("Device pairing QR code")
      }
      VStack(alignment: .leading, spacing: 10) {
        Text("Scan on the device. This invitation is valid for two minutes and pairs one device.")
        Button("Copy invitation") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(invitation, forType: .string)
        }
      }
    }.task(id: invitation) {
      if let cg = InvitationQR.image(invitation) {
        qr = NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
      }
    }
  }
}
struct Composer: View {
  @ObservedObject var host: Director
  var onError: (String) -> Void
  @State private var target = "paired"
  @State private var group = ""
  @State private var preset = ""
  @State private var text = ""
  @State private var feedback = ""
  @State private var expiry = 86400
  @State private var selected = Set<String>()
  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 14) {
        Label("Recipients", systemImage: "person.2.fill").font(.headline)
        ForEach([
          ("paired", "Paired devices", "ipad.and.iphone"), ("all", "Assigned cameras", "video"),
          ("cameras", "Select cameras", "video.badge.checkmark"), ("group", "Camera group", "rectangle.3.group"),
          ("devices", "Select devices", "checklist")
        ], id: \.0) { choice in
          Button {
            target = choice.0
          } label: {
            HStack(spacing: 9) {
              Image(systemName: choice.2).frame(width: 20)
              Text(choice.1)
              Spacer()
              if choice.0 == "paired" { Text("\(host.pairedDeviceIDs.count)").monospacedDigit() }
              if target == choice.0 { Image(systemName: "checkmark").accessibilityHidden(true) }
            }.padding(8).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .foregroundStyle(target == choice.0 ? Color.accentColor : .primary)
            .background(target == choice.0 ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityAddTraits(target == choice.0 ? .isSelected : [])
        }
        if target == "group" {
          Picker("Group", selection: $group) {
            Text("Choose group").tag("")
            ForEach(host.rows("group"), id: \.key) { Text($0.name).tag($0.key) }
          }
        }
        if target == "devices" || target == "cameras" {
          Divider()
          let options = host.rows(target == "devices" ? "device" : "camera").filter { $0.key != host.id }
          if options.isEmpty {
            Text(target == "devices" ? "No devices paired." : "No cameras configured.").foregroundStyle(.secondary)
          }
          ForEach(options, id: \.key) { row in
            Toggle(row.name, isOn: Binding(get: { selected.contains(row.key) }, set: {
              if $0 { selected.insert(row.key) } else { selected.remove(row.key) }
            }))
          }
        }
      }.padding(16).frame(width: 238, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Label("New cue", systemImage: "bubble.left.fill").font(.title3.bold())
          Spacer()
          Picker("Message", selection: $preset) {
            Text("Custom text").tag("")
            ForEach(host.rows("preset"), id: \.key) { Text($0.name).tag($0.key) }
          }.labelsHidden().fixedSize()
        }
        Group {
          if preset.isEmpty {
            TextField("Write a cue for the crew…", text: $text, axis: .vertical)
              .textFieldStyle(.plain).lineLimit(4...8).accessibilityLabel("Message text")
          } else {
            Text(host.row("preset", preset)["fields"]["text"].string ?? "").textSelection(.enabled)
          }
        }.font(.body).padding(14).frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
          .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
        HStack {
          Picker("Expires after", selection: $expiry) {
            Text("30 seconds").tag(30)
            Text("5 minutes").tag(300)
            Text("1 hour").tag(3600)
            Text("24 hours").tag(86400)
          }.fixedSize()
          Spacer()
          Button(action: send) { Label("Send cue", systemImage: "paperplane.fill") }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!host.running || (target == "paired" && host.pairedDeviceIDs.isEmpty)
              || (preset.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              || (target == "group" && group.isEmpty)
              || (["cameras", "devices"].contains(target) && selected.isEmpty))
        }
        if !feedback.isEmpty {
          Label(feedback, systemImage: "checkmark.circle").foregroundStyle(.secondary)
        } else if !host.running {
          Label("Start a session to send cues.", systemImage: "power").foregroundStyle(.secondary)
        }
      }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    }.onChange(of: target) { selected.removeAll(); feedback = "" }
  }

  private func send() {
    var address: [String: JSON] = ["kind": .text(target)]
    if target == "group" { address["groupId"] = .text(group) }
    if target == "devices" || target == "cameras" {
      address[target == "devices" ? "deviceIds" : "cameraIds"] = .array(
        selected.sorted().map(JSON.text))
    }
    do {
      let audience = target == "paired" ? try host.pairedDeviceTarget() : .object(address)
      let count = try host.send(target: audience, text: text, preset: preset.isEmpty ? nil : preset,ttlSeconds:expiry)
      feedback = "Queued for \(count) \(count == 1 ? "device" : "devices")."
      text = ""
    } catch {
      feedback = ""
      onError(String(describing: error))
    }
  }
}
