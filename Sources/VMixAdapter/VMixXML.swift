import Foundation
import SwitcherAdapters
import TallyDomain

public enum VMixXML {
  public static let byteLimit = 1_048_576

  public static func decode(_ data: Data, profile: VMixShowProfile? = nil) throws -> SwitcherSample
  {
    guard data.count <= byteLimit else { throw AdapterFault.oversized }
    guard let xml = String(data: data, encoding: .utf8), !data.contains(0),
      !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY")
    else { throw AdapterFault.invalidXML }
    let reader = StateReader()
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    parser.externalEntityResolvingPolicy = .never
    parser.delegate = reader
    let parsed = parser.parse()
    if let fault = reader.fault { throw fault }
    guard parsed, parser.parserError == nil else { throw AdapterFault.invalidXML }
    return try reader.snapshot(profile)
  }
}

/// Interpret only full paths. In particular, a nested mix's buses must never replace
/// the primary buses. Resolve numeric positions after the complete document is parsed.
private final class StateReader: NSObject, XMLParserDelegate {
  private struct Input {
    let key: UUID
    let name: String
    let type: String
  }

  var fault: AdapterFault?
  private var path: [String] = []
  private let singletons: Set<String> = [
    "inputs", "overlays", "active", "preview", "version", "fadeToBlack", "transitions",
  ]
  private var seen: Set<String> = []
  private var values: [String: String] = [:]
  private var inputs: [Int: Input] = [:]
  private var keys: Set<UUID> = []
  private var transitions: [Int: VMixShowProfile.Transition] = [:]
  private var slots: Set<Int> = []
  private var overlayActive = false
  private var composition = false
  private var scalar: String?

  private func reject(_ parser: XMLParser, _ reason: AdapterFault) {
    fault = reason
    parser.abortParsing()
  }

  private func position(_ text: String?) -> Int? {
    guard let text, let n = Int(text), n > 0, String(n) == text else { return nil }
    return n
  }

  func parser(
    _ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
    qualifiedName: String?, attributes attrs: [String: String]
  ) {
    guard path.count < 32, scalar == nil else {
      reject(parser, .invalidXML)
      return
    }
    path.append(element)
    if path.count == 1 && (element != "vmix" || attrs["xmlns"] != nil) {
      reject(parser, .invalidXML)
      return
    }
    if path.count == 2, singletons.contains(element) {
      guard seen.insert(element).inserted else {
        reject(parser, .invalidXML)
        return
      }
      if !["inputs", "overlays", "transitions"].contains(element) { scalar = "" }
    } else if path == ["vmix", "inputs", "input"] {
      guard let number = position(attrs["number"]),
        let key = attrs["key"].flatMap(UUID.init(uuidString:)),
        let name = attrs["title"], !name.isEmpty, let type = attrs["type"], !type.isEmpty,
        inputs[number] == nil, keys.insert(key).inserted
      else {
        reject(parser, .invalidInventory)
        return
      }
      inputs[number] = Input(key: key, name: name, type: type)
    } else if path == ["vmix", "overlays", "overlay"] {
      guard let slot = position(attrs["number"]), slots.insert(slot).inserted else {
        reject(parser, .invalidInventory)
        return
      }
      if attrs.keys.contains(where: { $0 != "number" }) { composition = true }
      scalar = ""
    } else if path == ["vmix", "transitions", "transition"] {
      guard let slot = position(attrs["number"]), transitions[slot] == nil,
        let effect = attrs["effect"], !effect.isEmpty,
        let duration = attrs["duration"].flatMap(Int.init), duration >= 0
      else {
        reject(parser, .invalidInventory)
        return
      }
      transitions[slot] = .init(effect: effect, duration: duration)
      if !Set(attrs.keys).isSubset(of: ["number", "effect", "duration"]) { composition = true }
    } else if path.count == 3 && ["inputs", "overlays", "transitions"].contains(path[1]) {
      reject(parser, .invalidInventory)
    } else if path.starts(with: ["vmix", "inputs", "input"])
      || (path.count == 2
        && ["mix", "mixes", "outputs", "transitionActive", "transitioning"].contains(element))
    {
      // This profile has no qualified interpretation for layers, extra mixes or routing overrides.
      composition = true
    }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    if scalar != nil { scalar?.append(string) }
  }
  func parser(_ parser: XMLParser, foundCDATA data: Data) {
    if let text = String(data: data, encoding: .utf8) {
      self.parser(parser, foundCharacters: text)
    } else {
      reject(parser, .invalidXML)
    }
  }
  func parser(
    _ parser: XMLParser, didEndElement element: String, namespaceURI: String?,
    qualifiedName: String?
  ) {
    if let scalar {
      let text = scalar.trimmingCharacters(in: .whitespacesAndNewlines)
      if path == ["vmix", "overlays", "overlay"] {
        overlayActive = overlayActive || !text.isEmpty
      } else {
        values[element] = text
      }
      self.scalar = nil
    }
    if !path.isEmpty { path.removeLast() }
  }

  func snapshot(_ profile: VMixShowProfile?) throws -> SwitcherSample {
    guard seen == singletons, !transitions.isEmpty, !slots.isEmpty, slots.max() == slots.count,
      let build = values["version"], !build.isEmpty,
      let pgm = position(values["active"]), inputs[pgm] != nil,
      let pvw = position(values["preview"]), inputs[pvw] != nil,
      let fade = values["fadeToBlack"]?.lowercased(), ["true", "false"].contains(fade)
    else { throw AdapterFault.invalidInventory }

    let gate: AdapterFault?
    let version = build.split(separator: ".", omittingEmptySubsequences: false)
    if version.count != 4 || version.first != "28"
      || version.contains(where: { $0.isEmpty || !$0.utf8.allSatisfy { (48...57).contains($0) } })
    {
      gate = .unexpectedBuild
    } else if fade == "true" {
      gate = .fadeToBlack
    } else if overlayActive {
      gate = .activeOverlay
    } else if composition || inputs.values.contains(where: { $0.type != "Capture" }) {
      gate = .unsupportedComposition
    } else if let profile {
      if build != profile.build {
        gate = .unexpectedBuild
      } else if keys != profile.inputKeys || slots.count != profile.overlayCount {
        gate = .changedInventory
      } else if transitions != profile.transitions {
        gate = .unsupportedComposition
      } else {
        gate = nil
      }
    } else {
      gate = .uncommissioned
    }

    var inventory: [String: ObservedInput] = [:]
    for (number, input) in inputs {
      let flags = gate == nil ? Flags(number == pgm, number == pvw) : Flags(nil, nil)
      inventory[input.key.uuidString.lowercased()] = ObservedInput(name: input.name, flags: flags)
    }
    return SwitcherSample(build: build, inputs: inventory, restriction: gate)
  }
}
