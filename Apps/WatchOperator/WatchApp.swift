import SwiftUI
import WatchConnectivity
import WatchKit

private struct WatchSnapshot: Sendable {
  var status: String
  var camera: String
  var tally: String
  var message: String
  var messageID: String?
  var messageState: String

  init(_ context: [String: Any]) {
    status = context["status"] as? String ?? "Waiting for iPhone"
    camera = context["camera"] as? String ?? "Camera unassigned"
    tally = context["tally"] as? String ?? "unknown"
    message = context["message"] as? String ?? ""
    messageID = context["messageID"] as? String
    messageState = context["messageState"] as? String ?? "delivered"
  }
}

@main
struct TallyCamWatchApp: App {
  @StateObject private var model = WatchOperator()

  var body: some Scene {
    WindowGroup { WatchOperatorView(model: model) }
  }
}

@MainActor
final class WatchOperator: NSObject, ObservableObject, WCSessionDelegate {
  @Published private(set) var status = "Open TallyCam on iPhone"
  @Published private(set) var camera = "Camera unassigned"
  @Published private(set) var tally = "unknown"
  @Published private(set) var message = ""
  @Published private(set) var messageID: String?
  @Published private(set) var acknowledged = false

  private let session: WCSession? = WCSession.isSupported() ? .default : nil
  private var lastTally = "unknown"
  private var secondLivePulse: Task<Void, Never>?
  private let talkbackHapticKey = "lastWatchTalkbackHaptic"

  override init() {
    super.init()
    session?.delegate = self
    session?.activate()
    #if DEBUG
      if let fixture = ProcessInfo.processInfo.environment["TALLYCAM_WATCH_FIXTURE"] {
        apply(
          WatchSnapshot([
            "status": "Connected · 12 ms", "camera": "Camera 1", "tally": fixture,
            "message": "Stand by camera one", "messageID": "fixture-message",
            "messageState": "delivered",
          ]))
        return
      }
    #endif
    if let context = session?.receivedApplicationContext, !context.isEmpty {
      apply(WatchSnapshot(context))
    }
  }

  func acknowledge() {
    guard let session, let messageID, !acknowledged else { return }
    acknowledged = true
    let action = ["action": "acknowledge", "messageID": messageID]
    if session.isReachable {
      session.sendMessage(action, replyHandler: nil) { [weak self] _ in
        Task { @MainActor in self?.acknowledged = false }
      }
    } else {
      session.transferUserInfo(action)
    }
  }

  private func apply(_ snapshot: WatchSnapshot) {
    status = snapshot.status
    camera = snapshot.camera
    message = snapshot.message
    messageID = snapshot.messageID
    acknowledged = snapshot.messageState == "acknowledged"
    if let nextMessage = snapshot.messageID, snapshot.messageState == "delivered",
      UserDefaults.standard.string(forKey: talkbackHapticKey) != nextMessage
    {
      WKInterfaceDevice.current().play(.click)
      UserDefaults.standard.set(nextMessage, forKey: talkbackHapticKey)
    }
    let next = snapshot.tally
    if next != lastTally {
      secondLivePulse?.cancel()
      if next == "preview" { WKInterfaceDevice.current().play(.directionUp) }
      if next == "program" {
        WKInterfaceDevice.current().play(.notification)
        secondLivePulse = Task {
          try? await Task.sleep(for: .milliseconds(300))
          guard !Task.isCancelled else { return }
          WKInterfaceDevice.current().play(.notification)
        }
      }
      lastTally = next
    }
    tally = next
  }

  nonisolated func session(
    _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
    error: Error?
  ) {}

  nonisolated func session(
    _ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]
  ) {
    let snapshot = WatchSnapshot(applicationContext)
    Task { @MainActor [weak self] in self?.apply(snapshot) }
  }
}

struct WatchOperatorView: View {
  @ObservedObject var model: WatchOperator

  private var colors: [Color] {
    switch model.tally {
    case "program": [Color(red: 0.94, green: 0.08, blue: 0.16), Color(red: 0.48, green: 0, blue: 0.08)]
    case "preview": [Color(red: 0.04, green: 0.75, blue: 0.27), Color(red: 0, green: 0.31, blue: 0.15)]
    case "amber": [Color(red: 0.95, green: 0.48, blue: 0.03), Color(red: 0.45, green: 0.20, blue: 0)]
    default: [Color(red: 0.09, green: 0.18, blue: 0.23), Color(red: 0.03, green: 0.05, blue: 0.08)]
    }
  }

  private var title: String {
    switch model.tally {
    case "program": "LIVE"
    case "messagingOnly": "TALKBACK"
    default: model.tally.uppercased()
    }
  }

  var body: some View {
    ZStack {
      LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        .ignoresSafeArea()
      ViewThatFits(in: .vertical) {
        content
        ScrollView { content }
      }
    }.accessibilityElement(children: .contain)
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Image(systemName: "video.fill")
        Text(model.camera).lineLimit(1)
        Spacer(minLength: 4)
        Circle().fill(model.status.hasPrefix("Connected") ? .white : .white.opacity(0.35))
          .frame(width: 7, height: 7)
      }.font(.caption.weight(.semibold))

      VStack(alignment: .leading, spacing: 0) {
        Text(title).font(.system(size: 40, weight: .black, design: .rounded))
          .minimumScaleFactor(0.48).lineLimit(1)
        Text(model.status).font(.caption2).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
      }.contentTransition(.opacity)

      if !model.message.isEmpty {
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 3) {
            Label("Talkback", systemImage: "waveform")
              .font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.72))
            Text(model.message).font(.callout.weight(.semibold)).lineLimit(2)
          }.frame(maxWidth: .infinity, alignment: .leading)
          Button {
            model.acknowledge()
          } label: {
            Image(systemName: model.acknowledged ? "checkmark.circle.fill" : "checkmark")
              .font(.headline.weight(.bold)).frame(width: 44, height: 44)
              .foregroundStyle(model.acknowledged ? Color.green : .black)
              .background(.white, in: Circle())
          }.buttonStyle(.plain).disabled(model.acknowledged)
            .accessibilityLabel(model.acknowledged ? "Acknowledged" : "Acknowledge talkback")
        }.padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 6)
          .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
              .strokeBorder(.white.opacity(0.16)))
      } else {
        Label("No current talkback", systemImage: "waveform")
          .font(.caption).foregroundStyle(.white.opacity(0.68))
      }
    }.padding(.horizontal, 10).padding(.vertical, 8)
  }
}
