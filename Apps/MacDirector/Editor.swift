import DirectorHost
import SwiftUI
import TallyProtocol

struct Editor: View {
  @ObservedObject var host: Director
  let draft: Draft
  let key: String
  @Environment(\.dismiss) var dismiss
  @State var name: String
  @State var text: String
  @State var model: String
  @State var address: String
  @State var profile: String
  @State var switcher: String
  @State var input: String
  @State var members: Set<String>
  @State private var result = ""
  @State private var testing = false
  init(host: Director, draft: Draft) {
    self.host = host
    self.draft = draft
    key = draft.row.key.isEmpty ? wireID() : draft.row.key
    let r = draft.row["fields"]
    let config = host.config(draft.row.key)
    _name = State(initialValue: r["name"].string ?? "")
    _text = State(initialValue: r["text"].string ?? "")
    let savedModel = config?.model ?? r["profile"].string ?? SwitcherSettings.models[0]
    _model = State(initialValue: SwitcherSettings.displayModel(savedModel))
    _address = State(initialValue: config?.endpoint ?? "")
    _profile = State(initialValue: config?.profile ?? "")
    _switcher = State(initialValue: r["source"]["switcherId"].string ?? "")
    _input = State(initialValue: r["source"]["inputId"].string ?? "")
    _members = State(initialValue: Set(r["cameraIds"].items.compactMap(\.string)))
  }
  var config: SwitcherSettings { .init(model: model, endpoint: address, profile: profile) }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text((draft.row == .null ? "Add " : "Edit ") + draft.kind).font(.title2.bold())
      Form {
        TextField("Name", text: $name)
        switch draft.kind {
        case "switcher": switcherForm
        case "camera":
          Picker("Switcher", selection: $switcher) {
            Text("Messaging only").tag("")
            ForEach(host.rows("switcher"), id: \.key) { Text($0.name).tag($0.key) }
          }.onChange(of: switcher) { input = "" }
          if !switcher.isEmpty {
            let available = host.observations[switcher]?.sample?.inputs ?? [:]
            if !available.isEmpty {
              Picker("Discovered inputs", selection: $input) {
                Text("Choose input").tag("")
                ForEach(available.keys.sorted(), id: \.self) {
                  Text(available[$0]!.name + " · " + $0).tag($0)
                }
              }
            }
            TextField("Input ID", text: $input)
          }
        case "group":
          ForEach(host.rows("camera"), id: \.key) { r in
            Toggle(
              r.name,
              isOn: Binding(
                get: { members.contains(r.key) },
                set: { if $0 { members.insert(r.key) } else { members.remove(r.key) } }))
          }
        case "preset": TextField("Message text", text: $text, axis: .vertical)
        default: EmptyView()
        }
      }.formStyle(.grouped)
      if !result.isEmpty {
        ScrollView {
          Text(result).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 95)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(
          name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(22).frame(width: 560, height: 500)
  }
  @ViewBuilder var switcherForm: some View {
    Picker("Model", selection: $model) { ForEach(SwitcherSettings.models, id: \.self) { Text($0) } }
    if model != SwitcherSettings.models[2] {
      TextField(
        model == SwitcherSettings.models[0] ? "ATEM IPv4 address" : "Web Controller URL",
        text: $address)
    }
    if model == SwitcherSettings.models[1] {
      TextField("Commissioned profile JSON (optional)", text: $profile, axis: .vertical).lineLimit(
        2...6)
    }
    Text(
      model == SwitcherSettings.models[0]
        ? "Enter the switcher’s Ethernet IP address. TallyCam detects the ATEM model and reads external-input Program and Preview tally through the Blackmagic Switchers SDK."
        : model == SwitcherSettings.models[1]
          ? "Main bus program and preview. A matching commissioned profile enables tally."
          : "Four synthetic inputs rotate program and preview every four seconds.")
    Button(testing ? "Testing…" : "Test connection and discover inputs") {
      testing = true
      Task {
        defer { testing = false }
        do {
          let sample = try await host.test(key, settings: config)
          result =
            ([sample.model, sample.build, sample.restriction?.reason ?? "Ready"].compactMap { $0 }
            + sample.inputs.keys.sorted().map { $0 + " · " + sample.inputs[$0]!.name }).joined(
              separator: "\n")
        } catch { result = String(describing: error) }
      }
    }.disabled(testing)
  }
  func save() {
    var fields: [String: JSON] = ["name": .text(name)]
    switch draft.kind {
    case "switcher": fields["profile"] = .text(model)
    case "camera":
      fields["source"] =
        switcher.isEmpty ? .null : ["switcherId": .text(switcher), "inputId": .text(input)]
    case "group": fields["cameraIds"] = .array(members.sorted().map(JSON.text))
    case "preset": fields["text"] = .text(text)
    default: return
    }
    do {
      try host.write(
        draft.kind, id: key, version: draft.row.version, fields: .object(fields),
        config: draft.kind == "switcher" ? config : nil)
      dismiss()
    } catch { result = "Could not save. " + String(describing: error) }
  }
}
