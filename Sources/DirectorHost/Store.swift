import Foundation
import SQLite3
import SessionCore

struct StoredSession: Codable {
  var ledger: Data
  var switchers: [String: SwitcherSettings]
  var address: String?
  var port: UInt16?
  var open: Bool
}
final class SessionStore {
  private let db: OpaquePointer
  private var revision: Int64 = 0
  init(url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    var handle: OpaquePointer?
    let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
    guard let handle, code == SQLITE_OK else {
      sqlite3_close(handle)
      throw SessionError("Cannot open session database")
    }
    db = handle
    sqlite3_busy_timeout(db, 1000)
    try execute("PRAGMA synchronous=FULL")
    let version = try prepare("PRAGMA user_version")
    let supported =
      sqlite3_step(version) == SQLITE_ROW && (0...1).contains(sqlite3_column_int(version, 0))
    sqlite3_finalize(version)
    guard supported else { throw SessionError("This session database requires a newer Director") }
    try execute(
      "CREATE TABLE IF NOT EXISTS session_v1 (id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL, payload BLOB NOT NULL)"
    )
    try execute("PRAGMA user_version=1")
  }
  deinit { sqlite3_close(db) }
  private func execute(_ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
  }
  private var failure: SessionError { SessionError(String(cString: sqlite3_errmsg(db))) }
  private func prepare(_ sql: String) throws -> OpaquePointer {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure }
    return stmt
  }
  func read() throws -> StoredSession? {
    let stmt = try prepare("SELECT revision,payload FROM session_v1 WHERE id=1")
    defer { sqlite3_finalize(stmt) }
    switch sqlite3_step(stmt) {
    case SQLITE_DONE: return nil
    case SQLITE_ROW:
      revision = sqlite3_column_int64(stmt, 0)
      guard let ptr = sqlite3_column_blob(stmt, 1) else {
        throw SessionError("Empty session record")
      }
      return try JSONDecoder().decode(
        StoredSession.self, from: Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, 1))))
    default: throw failure
    }
  }
  // One atomic statement commits the ledger, private adapter settings and session lifecycle together.
  func save(_ state: StoredSession) throws {
    let data = try JSONEncoder().encode(state)
    let sql =
      revision == 0
      ? "INSERT INTO session_v1 (id,payload,revision) VALUES (1,?,1)"
      : "UPDATE session_v1 SET payload=?,revision=revision+1 WHERE id=1 AND revision=?"
    let stmt = try prepare(sql)
    defer { sqlite3_finalize(stmt) }
    let bound = data.withUnsafeBytes {
      sqlite3_bind_blob64(
        stmt, 1, $0.baseAddress, UInt64($0.count),
        unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    guard bound == SQLITE_OK else { throw failure }
    if revision > 0 { sqlite3_bind_int64(stmt, 2, revision) }
    guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) == 1 else {
      throw SessionError(
        "Session commit failed. Close other Director instances and reopen. " + failure.description)
    }
    revision += 1
  }
}
