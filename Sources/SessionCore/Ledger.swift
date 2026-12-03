import CryptoKit
import Foundation
import TallyProtocol

public typealias SessionError = TallyProtocol.SessionError

package func randomSecret(bytes: Int) -> String {
  (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
}
func verifier(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }
func matchesSecret(_ text: String, _ hash: Data) -> Bool {
  let candidate = verifier(text)
  return candidate.count == hash.count
    && zip(candidate, hash).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
}

struct Grant: Codable, Equatable {
  var name: String
  let verifier: Data
  var role: String
  var revoked = false
}
struct Resource: Codable, Equatable {
  let version: Int
  let fields: JSON?
}
struct Receipt: Codable, Equatable {
  var id = wireID()
  var state = "sent"
  var attempts = 0
  var nextAttempt = 0
  var failure: String?
  var milestones: [String: Int] = [:]
  let camera: String?
}
struct Message: Codable, Equatable {
  var closed: Bool?
  let sender: String
  let fingerprint: Data
  let parent: JSON
  let accepted: Int
  let type: String
  var body: String?
  let expires: Int
  var recipients: [String: Receipt]
}
struct Mutation: Codable, Equatable {
  let type: String
  let fingerprint: Data
  let result: JSON
}
package struct Ledger: Codable, Equatable {
  var host = wireID()
  var session = wireID()
  var clockMs = 0
  var grants: [String: Grant] = [:]
  var resources: [String: [String: Resource]] = [:]
  var messages: [String: Message] = [:]
  var mutations: [String: Mutation] = [:]

}

/// Stable across object member order and server process restart.
func fingerprint(_ value: JSON) throws -> Data {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  return Data(SHA256.hash(data: try encoder.encode(value)))
}
