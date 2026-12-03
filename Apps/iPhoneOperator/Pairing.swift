import CryptoKit
import Foundation
import Network
import OperatorCore
import Security
import TallyProtocol

struct Pairing: Codable {
  var hostId: String
  var dnsName: String
  var caDER: Data
  var caSHA256: String
  var addresses: [String]
  var port: UInt16
  var inviteId: String?
  var inviteSecret: String?
  var displayName: String?
  var preferredMode: String?
  var device: String
  var credential: String

  init(invitation: String, route: String) throws {
    let p = try JSONDecoder().decode(JSON.self, from: Data(invitation.utf8))
    guard p["v"] == 1, let host = p["hostId"].string, UUID(uuidString: host) != nil,
      p["dnsName"].string == host + ".tallycam.invalid", let pin = p["caSHA256"].string,
      let cert = Data(base64Encoded: p["caDER"].string ?? ""), !cert.isEmpty,
      SHA256.hash(data: cert).map({ String(format: "%02x", $0) }).joined() == pin,
      SecCertificateCreateWithData(nil, cert as CFData) != nil,
      let port = p["port"].int.flatMap(UInt16.init(exactly:)), port > 0,
      let invite = p["inviteId"].string, UUID(uuidString: invite) != nil,
      let secret = p["inviteSecret"].string, secret.count == 32, secret.allSatisfy(\.isHexDigit)
    else { throw ClientError("Invalid Director invitation") }
    self.hostId = host
    dnsName = host + ".tallycam.invalid"
    caDER = cert
    caSHA256 = pin
    self.port = port
    addresses = p["addresses"].items.compactMap(\.string)
    inviteId = invite
    inviteSecret = secret
    preferredMode = p["role"].string == "director" ? "director" : "operator"
    device = wireID()
    credential = OperatorClient.randomCredential()
    if !route.isEmpty { try selectRoute(route) }
    guard addresses.first?.isEmpty == false else {
      throw ClientError("Enter the Mac’s LAN address")
    }

  }

  mutating func selectRoute(_ route: String) throws {
    let trimmed = route.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace || "/?#@".contains($0) })
    else { throw ClientError("Enter a LAN address and optional port") }
    let hostPort =
      trimmed.filter { $0 == ":" }.count > 1 && !trimmed.hasPrefix("[")
      ? "[" + trimmed + "]" : trimmed
    guard let parts = URLComponents(string: "wss://" + hostPort), let host = parts.host,
      !host.isEmpty
    else { throw ClientError("Invalid LAN address") }
    if let value = parts.port {
      guard let value = UInt16(exactly: value), value > 0 else { throw ClientError("Invalid port") }
      port = value
    }
    addresses = [host]
  }

  static func query(account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "org.tallycam.operator", kSecAttrAccount as String: account,
    ]
  }
  static func load(account: String = "director") throws -> Self? {
    var query = Self.query(account: account)
    query[kSecReturnData as String] = true
    var data: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &data)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = data as? Data else {
      throw ClientError("Unlock iPhone to read pairing")
    }
    return try JSONDecoder().decode(Self.self, from: bytes)
  }
  func save(account: String = "director") throws {
    let query = Self.query(account: account)
    let attrs =
      [
        kSecValueData as String: try JSONEncoder().encode(self),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ] as [String: Any]
    var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(query.merging(attrs) { _, new in new } as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw ClientError("Could not save pairing in Keychain") }
  }
  func socket(rejected: @escaping @Sendable () -> Void) throws -> NWConnection {
    guard let anchor = SecCertificateCreateWithData(nil, caDER as CFData),
      let address = addresses.first
    else { throw ClientError("Invalid saved pairing") }
    let tls = NWProtocolTLS.Options()
    let name = dnsName
    sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
    sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, name)
    sec_protocol_options_set_verify_block(
      tls.securityProtocolOptions,
      { _, ref, complete in
        let trust = sec_trust_copy_ref(ref).takeRetainedValue()
        let ok =
          SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, name as CFString)) == errSecSuccess
          && SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess
          && SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess
          && SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess
          && SecTrustEvaluateWithError(trust, nil)
        if !ok { DispatchQueue.main.sync { rejected() } }
        complete(ok)
      }, DispatchQueue(label: "org.tallycam.operator.trust"))
    let params = NWParameters(tls: tls)
    let ws = NWProtocolWebSocket.Options()
    ws.maximumMessageSize = 65536
    ws.setSubprotocols(["tallycam.v1"])
    params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
    var url = URLComponents()
    url.scheme = "wss"
    url.host = address.contains(":") && !address.hasPrefix("[") ? "[" + address + "]" : address
    url.port = Int(port)
    url.path = "/v1"
    guard let endpoint = url.url else { throw ClientError("Invalid LAN address") }
    return NWConnection(to: .url(endpoint), using: params)
  }
}
