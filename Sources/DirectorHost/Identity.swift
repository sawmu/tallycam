import CryptoKit
import Foundation
import Security
import SessionCore

/// Keys are passed to the system certificate utility on stdin. The temporary files contain public material only.
struct HostIdentity: Codable {
  let ca: Data
  let caKey: Data
  var leaf: Data
  var leafKey: Data
  var issued: Date
  var pin: String { SHA256.hash(data: ca).map { String(format: "%02x", $0) }.joined() }

  static func load(host: String) throws -> Self {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "org.tallycam.director.tls.v1", kSecAttrAccount as String: host,
      kSecUseDataProtectionKeychain as String: false,
    ]
    var read = query
    read[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(read as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data {
      let saved = try JSONDecoder().decode(Self.self, from: data)
      if Date().timeIntervalSince(saved.issued) < 300 * 86400 { return saved }
      let fresh = try issue(host: host, previous: saved)
      try check(
        SecItemUpdate(
          query as CFDictionary,
          [kSecValueData as String: try JSONEncoder().encode(fresh)] as CFDictionary))
      return fresh
    }
    guard status == errSecItemNotFound else {
      try check(status)
      throw SessionError("Unreadable TLS identity")
    }
    let fresh = try issue(host: host)
    var add = query
    add[kSecValueData as String] = try JSONEncoder().encode(fresh)
    add[kSecAttrLabel as String] = "TallyCam Director local TLS identity"
    try check(SecItemAdd(add as CFDictionary, nil))
    return fresh
  }
  private static func check(_ result: OSStatus) throws {
    guard result == errSecSuccess else {
      throw SessionError(
        "Keychain: " + (SecCopyErrorMessageString(result, nil) as String? ?? String(result)))
    }
  }
  static func issue(host: String, previous: Self? = nil) throws -> Self {
    guard UUID(uuidString: host) != nil else { throw SessionError("Invalid TLS hostname") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    func openssl(_ args: [String], key: P256.Signing.PrivateKey) throws -> Data {
      let task = Process()
      let input = Pipe()
      let output = Pipe()
      let err = Pipe()
      task.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
      task.currentDirectoryURL = dir
      task.arguments = args
      task.standardInput = input
      task.standardOutput = output
      task.standardError = err
      try task.run()
      try input.fileHandleForWriting.write(contentsOf: Data(key.pemRepresentation.utf8))
      try input.fileHandleForWriting.close()
      let data = output.fileHandleForReading.readDataToEndOfFile()
      task.waitUntilExit()
      guard task.terminationStatus == 0 else {
        throw SessionError(
          "Certificate issuance: "
            + String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
      }
      return data
    }
    let root =
      try previous.map { try P256.Signing.PrivateKey(rawRepresentation: $0.caKey) }
      ?? P256.Signing.PrivateKey()
    let key = P256.Signing.PrivateKey()
    let ca: Data
    if let previous {
      ca = previous.ca
    } else {
      try """
      [req]
      prompt=no
      distinguished_name=name
      x509_extensions=ca
      [name]
      CN=TallyCam \(host)
      [ca]
      basicConstraints=critical,CA:true,pathlen:0
      keyUsage=critical,keyCertSign,cRLSign
      subjectKeyIdentifier=hash
      """.write(to: dir.appendingPathComponent("ca.cnf"), atomically: true, encoding: .utf8)
      ca = try openssl(
        [
          "req", "-x509", "-new", "-sha256", "-days", "3650", "-key", "/dev/stdin", "-config",
          "ca.cnf", "-outform", "DER",
        ], key: root)
    }
    let pem =
      "-----BEGIN CERTIFICATE-----\n"
      + ca.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
      + "\n-----END CERTIFICATE-----\n"
    try pem.write(to: dir.appendingPathComponent("ca.pem"), atomically: true, encoding: .utf8)
    let name = host + ".tallycam.invalid"
    let csr = try openssl(["req", "-new", "-key", "/dev/stdin", "-subj", "/CN=" + name], key: key)
    try csr.write(to: dir.appendingPathComponent("leaf.req"))
    try
      ("basicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:"
      + name + "\n").write(
        to: dir.appendingPathComponent("leaf.cnf"), atomically: true, encoding: .utf8)
    let leaf = try openssl(
      [
        "x509", "-req", "-sha256", "-days", "365", "-in", "leaf.req", "-CA", "ca.pem", "-CAkey",
        "/dev/stdin", "-set_serial", "0x" + randomSecret(bytes: 16), "-extfile", "leaf.cnf",
        "-outform", "DER",
      ], key: root)
    return Self(
      ca: ca, caKey: root.rawRepresentation, leaf: leaf, leafKey: key.rawRepresentation,
      issued: Date())
  }
  func identity() throws -> sec_identity_t {
    let key = try P256.Signing.PrivateKey(rawRepresentation: leafKey)
    let attrs: [CFString: Any] = [
      kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
    ]
    guard
      let secKey = SecKeyCreateWithData(
        key.x963Representation as CFData, attrs as CFDictionary, nil),
      let cert = SecCertificateCreateWithData(nil, leaf as CFData),
      let ident = SecIdentityCreate(nil, cert, secKey), let value = sec_identity_create(ident)
    else { throw SessionError("Cannot load TLS identity") }
    return value
  }
}
