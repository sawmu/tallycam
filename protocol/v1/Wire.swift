import Foundation

public enum Origin: String, Sendable { case client, server }
public func wireID() -> String { UUID().uuidString.lowercased() }

public struct Frame: Sendable, Equatable {
  public let type: String
  public let id: String
  public let sender: String
  public let session: String?
  public let epoch: String?
  public let timestamp: String
  public let payload: JSON

  public init(
    _ type: String, sender: String, session: String? = nil, epoch: String? = nil,
    payload: JSON, id: String = wireID(), timestamp: String
  ) {
    self.type = type
    self.sender = sender
    self.session = session
    self.epoch = epoch
    self.payload = payload
    self.id = id
    self.timestamp = timestamp
  }
  public func encoded() throws -> Data {
    let json: JSON = [
      "v": 1, "type": .text(type), "id": .text(id), "senderId": .text(sender),
      "sessionId": session.map(JSON.text) ?? .null, "epochId": epoch.map(JSON.text) ?? .null,
      "ts": .text(timestamp), "payload": payload,
    ]
    return try JSONEncoder().encode(json)
  }
}

/// Evaluates the vocabulary used by the bundled, closed v1 schema.
/// Dispatching by the unique type discriminator avoids testing unrelated message branches.
public struct Wire: Sendable {
  private let root: JSON
  private let branches: [String: JSON]
  private let patterns: [String: NSRegularExpression]
  public init() throws {
    guard let url = Bundle.module.url(forResource: "schema", withExtension: "json") else {
      throw WireError.invalid
    }
    root = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: url))
    branches = Dictionary(
      uniqueKeysWithValues: root["oneOf"].items.map {
        ($0["properties"]["type"]["const"].string!, $0)
      })
    func collectPatterns(_ node: JSON) -> Set<String> {
      var result = Set<String>()
      if let pattern = node["pattern"].string { result.insert(pattern) }
      for child in node.fields.values { result.formUnion(collectPatterns(child)) }
      for child in node.items { result.formUnion(collectPatterns(child)) }
      return result
    }
    patterns = try Dictionary(
      uniqueKeysWithValues: collectPatterns(root).map { ($0, try NSRegularExpression(pattern: $0)) }
    )
  }

  public func decode(_ data: Data, from origin: Origin) throws -> Frame {
    guard data.count <= 65_536, String(data: data, encoding: .utf8) != nil else {
      throw WireError.invalid
    }
    var reader = WireParser(data)
    let frame = try reader.parse()
    guard frame["v"].int != nil else { throw WireError.invalid }
    guard frame["v"] == 1 else { throw WireError.unsupportedVersion }
    guard let type = frame["type"].string, let branch = branches[type],
      matchesObject(frame, root), matchesObject(frame, branch),
      (frame["sessionId"] == .null) == (frame["epochId"] == .null)
    else { throw WireError.invalid }
    guard branch["x-direction"].string == origin.rawValue || branch["x-direction"] == "both" else {
      throw WireError.wrongDirection
    }
    let p = frame["payload"]
    if type == "auth.ok" || type == "pair.accepted" {
      guard p["hostId"] == frame["senderId"] else { throw WireError.invalid }
    }
    if type == "snapshot.page" || type == "state.delta" {
      var seen = Set<String>()
      for record in p["records"].items + p["upserts"].items + p["deletes"].items {
        let key = record["kind"].string! + "/" + record["id"].string!
        guard seen.insert(key).inserted else { throw WireError.invalid }
        if record["kind"] == "cameraState", let state = record["state"].string {
          let bound = record["switcherId"] != .null
          guard bound == (record["inputId"] != .null),
            state == "unknown" || (state == "messagingOnly") == !bound
          else { throw WireError.invalid }
        }
      }
    }
    if type == "auth.ok" {
      guard (p["sessionId"] == .null) == (p["epochId"] == .null),
        p["allowedModes"].items.contains(p["effectiveMode"]),
        p["heartbeatMs"].int! > 0, p["leaseMs"].int! > p["heartbeatMs"].int!
      else { throw WireError.invalid }
    }
    if type == "error" {
      let retryable = ["unavailable", "rateLimited"].contains(p["code"].string!)
      guard p["retryable"] == .bool(retryable), retryable || p.fields["retryAfterMs"] == nil else {
        throw WireError.invalid
      }
    }
    return Frame(
      type, sender: frame["senderId"].string!, session: frame["sessionId"].string,
      epoch: frame["epochId"].string, payload: p, id: frame["id"].string!,
      timestamp: frame["ts"].string!)
  }

  private func matchesObject(_ value: JSON, _ schema: JSON) -> Bool {
    guard case .object(let fields) = value else { return false }
    let properties = schema["properties"].fields
    if schema["additionalProperties"] == false && !fields.keys.allSatisfy({ properties[$0] != nil })
    {
      return false
    }
    for key in schema["required"].items where fields[key.string!] == nil { return false }
    for (key, field) in fields {
      if let rule = properties[key], !matches(field, rule) { return false }
    }
    return true
  }

  private func matches(_ value: JSON, _ rule: JSON) -> Bool {
    if let ref = rule["$ref"].string {
      return matches(value, root["$defs"][String(ref.dropFirst(8))])
    }
    if let constant = rule.fields["const"] { return value == constant }
    if case .array(let options) = rule["enum"] { return options.contains(value) }
    if case .array(let choices) = rule["oneOf"] {
      // Alternatives in v1 have disjoint types, discriminators or required property sets.
      return choices.contains { matches(value, $0) }
    }
    switch rule["type"].string {
    case "object": return matchesObject(value, rule)
    case "null": return value == .null
    case "boolean":
      if case .bool = value { return true }
      return false
    case "integer":
      guard let n = value.int else { return false }
      return n >= (rule["minimum"].int ?? 0) && n <= (rule["maximum"].int ?? Int.max)
    case "array":
      guard case .array(let items) = value, items.count >= (rule["minItems"].int ?? 0) else {
        return false
      }
      if rule["uniqueItems"] == true {
        // The schema uses uniqueItems only on string identifiers and modes.
        guard Set(items.compactMap(\.string)).count == items.count else { return false }
      }
      return items.allSatisfy { matches($0, rule["items"]) }
    case "string":
      guard let s = value.string else { return false }
      let length = s.unicodeScalars.count
      guard length >= (rule["minLength"].int ?? 0), length <= (rule["maxLength"].int ?? Int.max),
        s.utf8.count <= (rule["x-maxUTF8Bytes"].int ?? Int.max)
      else { return false }
      if let pattern = rule["pattern"].string {
        let range = NSRange(s.startIndex..., in: s)
        guard patterns[pattern]?.firstMatch(in: s, range: range)?.range == range else {
          return false
        }
      }
      if rule["format"] == "date-time" {
        let bytes = Array(s.utf8)
        guard bytes.count == 24 else { return false }
        func number(_ range: Range<Int>) -> Int {
          Int(String(decoding: bytes[range], as: UTF8.self)) ?? -1
        }
        let year = number(0..<4)
        let month = number(5..<7)
        let day = number(8..<10)
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...12).contains(month) && (1...days[month - 1]).contains(day)
          && (0...23).contains(number(11..<13)) && (0...59).contains(number(14..<16))
          && (0...59).contains(number(17..<19))
      }
      return true
    default: return false
    }
  }
}
