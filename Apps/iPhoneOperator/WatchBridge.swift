import Foundation
import WatchConnectivity

@MainActor
final class WatchBridge: NSObject, ObservableObject, WCSessionDelegate {
  private weak var station: Operator?
  private let session: WCSession? = WCSession.isSupported() ? .default : nil

  override init() {
    super.init()
    session?.delegate = self
    session?.activate()
  }

  func attach(_ station: Operator) {
    self.station = station
    update(station)
  }

  func update(_ station: Operator) {
    guard let session, session.activationState == .activated else { return }
    let messageID = station.messages.first
    var context: [String: Any] = [
      "status": station.status,
      "camera": station.cameraFields["name"].string ?? "Camera unassigned",
      "tally": station.tally,
      "updatedAt": Date().timeIntervalSince1970,
    ]
    if let messageID {
      context["messageID"] = messageID
      context["message"] = station.client?.inbox[messageID]?["text"].string ?? ""
      context["messageState"] = station.client?.receiptStates[messageID] ?? "delivered"
    }
    try? session.updateApplicationContext(context)
  }

  nonisolated func session(
    _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {
    guard activationState == .activated else { return }
    Task { @MainActor [weak self] in
      if let station = self?.station { self?.update(station) }
    }
  }

  nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
  nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

  nonisolated func session(
    _ session: WCSession, didReceiveMessage message: [String: Any]
  ) {
    receive(message)
  }

  nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
    receive(userInfo)
  }

  nonisolated private func receive(_ message: [String: Any]) {
    guard message["action"] as? String == "acknowledge",
      let messageID = message["messageID"] as? String else { return }
    Task { @MainActor [weak self] in
      guard let station = self?.station, station.messages.contains(messageID) else { return }
      station.mark(messageID, seen: false)
      self?.update(station)
    }
  }
}
