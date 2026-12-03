import Foundation
import SwitcherAdapters

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

final class VMixHTTP: Sendable {
  let url: URL
  let session: URLSession
  init(endpoint: URL) throws {
    guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false),
      parts.scheme?.lowercased() == "http", let host = parts.host, !host.isEmpty,
      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
      ["", "/", "/api", "/api/"].contains(parts.percentEncodedPath),
      (1...65535).contains(parts.port ?? 80)
    else { throw AdapterFault.configuration }
    parts.path = "/api/"
    guard let url = parts.url else { throw AdapterFault.configuration }
    self.url = url
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 1.5
    config.timeoutIntervalForResource = 1.5
    session = URLSession(configuration: config)
  }
  deinit { session.invalidateAndCancel() }
  func get() async throws -> Data {
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
    do {
      let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
      defer { bytes.task.cancel() }
      guard let http = response as? HTTPURLResponse else { throw AdapterFault.transport }
      switch http.statusCode {
      case 200: break
      case 401, 403: throw AdapterFault.accessDenied
      default: throw AdapterFault.http(http.statusCode)
      }
      guard response.expectedContentLength <= VMixXML.byteLimit else {
        throw AdapterFault.oversized
      }
      var result = Data()
      for try await byte in bytes {
        guard result.count < VMixXML.byteLimit else { throw AdapterFault.oversized }
        result.append(byte)
      }
      return result
    } catch let fault as AdapterFault { throw fault } catch let error as URLError
      where error.code == .timedOut
    { throw AdapterFault.timeout } catch {
      try Task.checkCancellation()
      throw AdapterFault.transport
    }
  }
}
