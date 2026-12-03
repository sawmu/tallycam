import Foundation

/// The wire profile permits safe, nonnegative integer tokens only.
public enum JSON: Equatable, Sendable, Codable {
  case null
  case bool(Bool)
  case number(Int)
  case text(String)
  case array([JSON])
  case object([String: JSON])

  public var fields: [String: JSON] { if case .object(let x) = self { x } else { [:] } }
  public var items: [JSON] { if case .array(let x) = self { x } else { [] } }
  public var string: String? { if case .text(let x) = self { x } else { nil } }
  public var int: Int? { if case .number(let x) = self { x } else { nil } }
  public subscript(_ key: String) -> JSON { fields[key] ?? .null }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let x = try? c.decode(Bool.self) {
      self = .bool(x)
    } else if let x = try? c.decode(Int.self) {
      self = .number(x)
    } else if let x = try? c.decode(String.self) {
      self = .text(x)
    } else if let x = try? c.decode([JSON].self) {
      self = .array(x)
    } else {
      self = .object(try c.decode([String: JSON].self))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .null: try c.encodeNil()
    case .bool(let x): try c.encode(x)
    case .number(let x): try c.encode(x)
    case .text(let x): try c.encode(x)
    case .array(let x): try c.encode(x)
    case .object(let x): try c.encode(x)
    }
  }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral,
  ExpressibleByBooleanLiteral,
  ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral, ExpressibleByNilLiteral
{
  public init(stringLiteral value: String) { self = .text(value) }
  public init(integerLiteral value: Int) { self = .number(value) }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(dictionaryLiteral values: (String, JSON)...) {
    self = .object(Dictionary(uniqueKeysWithValues: values))
  }
  public init(arrayLiteral elements: JSON...) { self = .array(elements) }
  public init(nilLiteral: ()) { self = .null }
}

public enum WireError: String, Error { case invalid, unsupportedVersion, wrongDirection }

/// Decode keys before comparing them, including keys written with JSON escapes.
/// Containers are bounded before recursion and numbers before conversion.
struct WireParser {
  let bytes: [UInt8]
  private var index = 0
  init(_ data: Data) { bytes = Array(data) }
  private var next: UInt8? { index < bytes.count ? bytes[index] : nil }

  mutating func parse() throws -> JSON {
    let value = try read(depth: 0)
    skipWhitespace()
    guard index == bytes.count else { throw WireError.invalid }
    return value
  }

  private mutating func skipWhitespace() {
    while let b = next, b == 32 || b == 9 || b == 10 || b == 13 { index += 1 }
  }
  private mutating func consume(_ b: UInt8) -> Bool {
    guard next == b else { return false }
    index += 1
    return true
  }
  private mutating func string() throws -> String {
    let start = index
    guard consume(34) else { throw WireError.invalid }
    while let byte = next {
      index += 1
      if byte == 92 {
        guard next != nil else { break }
        index += 1
      } else if byte == 34 {
        guard let result = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index]))
        else {
          throw WireError.invalid
        }
        return result
      }
    }
    throw WireError.invalid
  }
  private mutating func read(depth: Int) throws -> JSON {
    skipWhitespace()
    guard depth <= 16, let byte = next else { throw WireError.invalid }
    switch byte {
    case 123:
      index += 1
      var fields: [String: JSON] = [:]
      skipWhitespace()
      if consume(125) { return .object(fields) }
      repeat {
        skipWhitespace()
        let key = try string()
        skipWhitespace()
        guard fields[key] == nil, consume(58) else { throw WireError.invalid }
        fields[key] = try read(depth: depth + 1)
        skipWhitespace()
      } while consume(44)
      guard consume(125) else { throw WireError.invalid }
      return .object(fields)
    case 91:
      index += 1
      var values = [JSON]()
      skipWhitespace()
      if consume(93) { return .array(values) }
      repeat {
        values.append(try read(depth: depth + 1))
        skipWhitespace()
      } while consume(44)
      guard consume(93) else { throw WireError.invalid }
      return .array(values)
    case 34: return .text(try string())
    case 48...57:
      let start = index
      while let digit = next, (48...57).contains(digit) { index += 1 }
      guard index - start == 1 || byte != 48,
        let value = Int(String(decoding: bytes[start..<index], as: UTF8.self)),
        value <= 9_007_199_254_740_991
      else { throw WireError.invalid }
      return .number(value)
    default:
      for (token, value): (String, JSON) in [
        ("true", .bool(true)), ("false", .bool(false)), ("null", .null),
      ] {
        if bytes[index...].starts(with: token.utf8) {
          index += token.utf8.count
          return value
        }
      }
      throw WireError.invalid
    }
  }
}
