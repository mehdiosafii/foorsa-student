import AVFAudio
import CallKit
import PushKit
import UIKit
import WebRTC

/// Team calls that ring this iPhone like WhatsApp: on the phone's own call
/// screen, locked or with the app closed.
///
/// Apple wakes the app with a PushKit push (staffCallRing.service.ts in
/// foorsa-reward), and the app must show the call at once or Apple stops
/// waking it. The person may answer from the lock screen, where neither the
/// CRM's page nor Flutter runs, so the whole call is held here, in Swift: the
/// ring's own key opens this one call (`/api/chat/calls/native`), the two sides
/// meet on the call's Realtime channel as two pages do
/// (src/lib/call/callSignaling.ts), and the sound goes phone to phone.
///
/// The page asks `callState` before ringing itself (phoneTakesCall in
/// src/lib/nativeBridge.ts), so an open app never rings twice.
final class StaffCalls: NSObject {
  static let shared = StaffCalls()

  private var registry: PKPushRegistry?
  private let provider: CXProvider
  private var call: StaffCall?
  /// The calling token, sent to the CRM with the notifications' one.
  private(set) var token: String?
  private var waiting: [(String?) -> Void] = []

  private override init() {
    let configuration = CXProviderConfiguration()
    configuration.supportsVideo = false
    configuration.maximumCallGroups = 1
    configuration.maximumCallsPerCallGroup = 1
    configuration.supportedHandleTypes = [.generic]
    // A call in Recents would do nothing when tapped: calls start in the chat.
    configuration.includesCallsInRecents = false
    provider = CXProvider(configuration: configuration)
    super.init()
    provider.setDelegate(self, queue: .main)
  }

  /// Before launch ends, as Apple asks: a push may be what launched the app.
  func start() {
    // CallKit decides when the microphone and speaker are ours.
    RTCAudioSession.sharedInstance().useManualAudio = true
    RTCAudioSession.sharedInstance().isAudioEnabled = false
    let registry = PKPushRegistry(queue: .main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    self.registry = registry
  }

  func requestToken(_ done: @escaping (String?) -> Void) {
    if let token = token { return done(token) }
    waiting.append(done)
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.flush() }
  }

  /// The call ringing or being talked on, for the page.
  var state: [String: Any] {
    guard let call = call else { return ["callId": NSNull(), "state": "none"] }
    return ["callId": call.callId, "state": call.answered ? "answered" : "ringing"]
  }

  private func flush() {
    let pending = waiting
    waiting = []
    pending.forEach { $0(token) }
  }

  /// The call is over: off the phone's screen, with Apple's own word for why.
  fileprivate func over(_ ended: StaffCall, _ reason: CXCallEndedReason?) {
    if let reason = reason { provider.reportCall(with: ended.uuid, endedAt: nil, reason: reason) }
    if call === ended { call = nil }
  }
}

extension StaffCalls: PKPushRegistryDelegate {
  func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
    guard type == .voIP else { return }
    token = credentials.token.map { String(format: "%02x", $0) }.joined()
    flush()
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    token = nil
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    let info = payload.dictionaryPayload
    let incoming = StaffCall(info)
    let update = CXCallUpdate()
    let name = (info["callerName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Foorsa"
    update.remoteHandle = CXHandle(type: .generic, value: name)
    update.localizedCallerName = name
    update.hasVideo = false
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsDTMF = false
    let uuid = incoming?.uuid ?? UUID()
    // Every push is shown, whatever it holds: Apple stops waking an app that does not.
    provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
      DispatchQueue.main.async {
        defer { completion() }
        guard let self = self else { return }
        guard let incoming = incoming, error == nil, self.call == nil, !incoming.expired else {
          if error == nil { self.provider.reportCall(with: uuid, endedAt: nil, reason: .unanswered) }
          return
        }
        self.call = incoming
        incoming.ring()
      }
    }
  }
}

extension StaffCalls: CXProviderDelegate {
  func providerDidReset(_ provider: CXProvider) {
    call?.hangUp()
    call = nil
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    guard let call = call, call.uuid == action.callUUID else { return action.fail() }
    let audio = RTCAudioSession.sharedInstance()
    audio.lockForConfiguration()
    try? audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
    audio.unlockForConfiguration()
    call.answer()
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    if let call = call, call.uuid == action.callUUID {
      call.hangUp()
      self.call = nil
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
    call?.muted = action.isMuted
    action.fulfill()
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
    RTCAudioSession.sharedInstance().isAudioEnabled = true
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
    RTCAudioSession.sharedInstance().isAudioEnabled = false
  }
}

/// One incoming team call, from its ring to its end. Everything on the main queue.
final class StaffCall: NSObject {
  let uuid = UUID()
  let callId: Int
  private let key: String
  private let expiresAt: Date
  private(set) var answered = false
  private var closed = false
  private var timer: Timer?
  private var asking = false
  private var signal: StaffCallSignal?
  private var peer: RTCPeerConnection?
  private var microphone: RTCAudioTrack?
  private var early: [RTCIceCandidate] = []
  private var connectedOnce = false
  private var brokenSince: Date?
  private var lastPulse = Date.distantPast
  private var background = UIBackgroundTaskIdentifier.invalid

  var muted = false { didSet { microphone?.isEnabled = !muted } }
  var expired: Bool { expiresAt < Date() }

  private static let endpoint = URL(string: "https://home.foorsa.ma/api/chat/calls/native")!
  private static let factory: RTCPeerConnectionFactory = {
    RTCInitializeSSL()
    return RTCPeerConnectionFactory()
  }()

  init?(_ payload: [AnyHashable: Any]) {
    let dates = ISO8601DateFormatter()
    dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard payload["type"] as? String == "staff_call",
          let id = (payload["callId"] as? String).flatMap(Int.init), id > 0,
          let key = payload["key"] as? String, !key.isEmpty,
          let until = (payload["expiresAt"] as? String).flatMap({ dates.date(from: $0) })
    else { return nil }
    callId = id
    self.key = key
    expiresAt = until
  }

  /// While it rings: has the caller given up, or was it answered on a computer?
  func ring() {
    watch(every: 2)
  }

  func answer() {
    guard !answered, !closed else { return }
    answered = true
    background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.release() }
    ask("join") { [weak self] code, body in
      guard let self = self, !self.closed else { return }
      guard code == 200, let body = body, let me = body["self"] as? String,
            let channel = body["channelToken"] as? String,
            let realtime = body["realtime"] as? [String: Any],
            let url = realtime["url"] as? String, let publicKey = realtime["key"] as? String
      else { return self.finish(code == 409 ? .remoteEnded : .failed, op: code == 409 ? nil : "fail") }
      self.open(iceServers: body["iceServers"] as? [[String: Any]] ?? [])
      let signal = StaffCallSignal(url: url, key: publicKey, channel: channel, me: me)
      signal.onMessage = { [weak self] in self?.heard($0) }
      signal.onReady = { [weak self] in
        guard let self = self, !self.closed else { return }
        self.ask("answer") { [weak self] code, _ in
          guard let self = self, !self.closed else { return }
          guard code == 200 else { return self.finish(.failed, op: "fail") }
          self.signal?.send("accept")
        }
      }
      self.signal = signal
      signal.connect()
      // No sound half a minute after answering: say so rather than hold a silent call.
      DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
        guard let self = self, !self.closed, !self.connectedOnce else { return }
        self.signal?.send("end")
        self.finish(.failed, op: "fail")
      }
    }
  }

  /// The person's own red button: declines while it rings, ends once answered.
  func hangUp() {
    guard !closed else { return }
    if answered { signal?.send("end") }
    finish(nil, op: answered ? "end" : "decline")
  }

  private func heard(_ message: [String: Any]) {
    guard !closed, let event = message["event"] as? String else { return }
    switch event {
    case "offer":
      guard let sdp = (message["sdp"] as? [String: Any])?["sdp"] as? String, let peer = peer else { return }
      peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: sdp)) { [weak self] error in
        DispatchQueue.main.async {
          guard let self = self, !self.closed, error == nil else { return }
          self.early.forEach { peer.add($0) { _ in } }
          self.early = []
          self.reply(on: peer)
        }
      }
    case "ice":
      guard let raw = message["candidate"] as? [String: Any], let line = raw["candidate"] as? String, !line.isEmpty else { return }
      let candidate = RTCIceCandidate(
        sdp: line,
        sdpMLineIndex: (raw["sdpMLineIndex"] as? NSNumber)?.int32Value ?? 0,
        sdpMid: raw["sdpMid"] as? String
      )
      if peer?.remoteDescription == nil { early.append(candidate) } else { peer?.add(candidate) { _ in } }
    case "end", "cancel", "reject":
      finish(.remoteEnded, op: "end")
    default:
      break
    }
  }

  private func reply(on peer: RTCPeerConnection) {
    peer.answer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) { [weak self] answer, _ in
      guard let answer = answer else { return }
      peer.setLocalDescription(answer) { error in
        guard error == nil else { return }
        DispatchQueue.main.async {
          self?.signal?.send("answer", ["sdp": ["type": "answer", "sdp": answer.sdp]])
        }
      }
    }
  }

  private func open(iceServers: [[String: Any]]) {
    let configuration = RTCConfiguration()
    configuration.sdpSemantics = .unifiedPlan
    configuration.continualGatheringPolicy = .gatherContinually
    configuration.iceServers = iceServers.compactMap { server in
      let urls = server["urls"] as? [String] ?? (server["urls"] as? String).map { [$0] } ?? []
      guard !urls.isEmpty else { return nil }
      return RTCIceServer(urlStrings: urls, username: server["username"] as? String, credential: server["credential"] as? String)
    }
    let none = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    guard let peer = StaffCall.factory.peerConnection(with: configuration, constraints: none, delegate: self) else { return }
    let track = StaffCall.factory.audioTrack(with: StaffCall.factory.audioSource(with: none), trackId: "audio0")
    track.isEnabled = !muted
    _ = peer.add(track, streamIds: ["call"])
    microphone = track
    self.peer = peer
  }

  private func watch(every seconds: TimeInterval) {
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in self?.look() }
  }

  private func look() {
    guard !closed else { return }
    if let since = brokenSince, Date().timeIntervalSince(since) > 25 {
      signal?.send("end")
      return finish(.failed, op: "end")
    }
    if !answered, expiresAt.addingTimeInterval(5) < Date() { return finish(.unanswered, op: nil) }
    if connectedOnce, Date().timeIntervalSince(lastPulse) > 25 {
      lastPulse = Date()
      ask("pulse") { _, _ in }
    }
    guard !asking else { return }
    asking = true
    ask("get") { [weak self] code, body in
      guard let self = self else { return }
      self.asking = false
      guard !self.closed, code == 200, let status = body?["status"] as? String else { return }
      if status == "accepted" {
        if !self.answered { self.finish(.answeredElsewhere, op: nil) }
      } else if !["initiated", "ringing"].contains(status) {
        self.finish(self.answered ? .remoteEnded : status == "rejected" ? .declinedElsewhere : .unanswered, op: nil)
      }
    }
  }

  private func finish(_ reason: CXCallEndedReason?, op: String?) {
    guard !closed else { return }
    closed = true
    timer?.invalidate()
    if background == .invalid {
      background = UIApplication.shared.beginBackgroundTask { [weak self] in self?.release() }
    }
    if let op = op { ask(op) { _, _ in self.release() } } else { release() }
    peer?.close()
    peer = nil
    microphone = nil
    // The last word ("end") has a moment to leave before the line closes.
    let line = signal
    signal = nil
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { line?.close() }
    StaffCalls.shared.over(self, reason)
  }

  private func release() {
    guard background != .invalid else { return }
    UIApplication.shared.endBackgroundTask(background)
    background = .invalid
  }

  private func ask(_ op: String, _ done: @escaping (Int, [String: Any]?) -> Void) {
    var request = URLRequest(url: StaffCall.endpoint, timeoutInterval: 12)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONSerialization.data(withJSONObject: ["key": key, "op": op])
    URLSession.shared.dataTask(with: request) { data, response, _ in
      let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
      let code = (response as? HTTPURLResponse)?.statusCode ?? 0
      DispatchQueue.main.async { done(code, body) }
    }.resume()
  }
}

extension StaffCall: RTCPeerConnectionDelegate {
  func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
    DispatchQueue.main.async {
      guard !self.closed else { return }
      switch newState {
      case .connected:
        self.brokenSince = nil
        if !self.connectedOnce {
          self.connectedOnce = true
          self.watch(every: 5)
        }
        self.release()
      case .disconnected, .failed:
        // The caller's side restarts the line; it has a while to come back.
        if self.brokenSince == nil { self.brokenSince = Date() }
      default:
        break
      }
    }
  }

  func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
    DispatchQueue.main.async {
      self.signal?.send("ice", ["candidate": [
        "candidate": candidate.sdp,
        "sdpMid": candidate.sdpMid ?? "0",
        "sdpMLineIndex": candidate.sdpMLineIndex,
      ]])
    }
  }

  func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
  func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

/// The call's own Supabase Realtime channel, as supabase-js speaks it: join
/// `realtime:call:<token>`, then `signal` broadcasts both ways.
final class StaffCallSignal: NSObject {
  var onReady: (() -> Void)?
  var onMessage: (([String: Any]) -> Void)?

  private let address: URL?
  private let key: String
  private let topic: String
  private let me: String
  private var socket: URLSessionWebSocketTask?
  private var ref = 0
  private var joined = false
  private var announced = false
  private var closed = false
  private var retries = 0
  private var queue: [[String: Any]] = []
  private var heartbeat: Timer?

  init(url: String, key: String, channel: String, me: String) {
    var parts = URLComponents(string: url)
    parts?.scheme = "wss"
    parts?.path = "/realtime/v1/websocket"
    parts?.queryItems = [URLQueryItem(name: "apikey", value: key), URLQueryItem(name: "vsn", value: "1.0.0")]
    address = parts?.url
    self.key = key
    topic = "realtime:call:\(channel)"
    self.me = me
  }

  func connect() {
    guard !closed, let address = address else { return }
    let socket = URLSession.shared.webSocketTask(with: address)
    self.socket = socket
    socket.resume()
    var join: [String: Any] = ["config": [
      "broadcast": ["self": false, "ack": false], "presence": ["key": ""], "postgres_changes": [], "private": false,
    ] as [String: Any]]
    // Only a key that is itself a token goes along as one.
    if key.hasPrefix("eyJ") { join["access_token"] = key }
    write(topic, "phx_join", join)
    listen(socket)
    heartbeat?.invalidate()
    heartbeat = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
      self?.write("phoenix", "heartbeat", [:])
    }
  }

  func send(_ event: String, _ data: [String: Any] = [:]) {
    var message = data
    message["event"] = event
    message["from"] = me
    if joined { broadcast(message) } else { queue.append(message) }
  }

  func close() {
    closed = true
    heartbeat?.invalidate()
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
  }

  private func broadcast(_ message: [String: Any]) {
    write(topic, "broadcast", ["type": "broadcast", "event": "signal", "payload": message])
  }

  private func write(_ topic: String, _ event: String, _ payload: [String: Any]) {
    ref += 1
    let frame: [String: Any] = ["topic": topic, "event": event, "payload": payload, "ref": String(ref)]
    guard let data = try? JSONSerialization.data(withJSONObject: frame), let text = String(data: data, encoding: .utf8) else { return }
    socket?.send(.string(text)) { _ in }
  }

  private func listen(_ socket: URLSessionWebSocketTask) {
    socket.receive { [weak self] result in
      DispatchQueue.main.async {
        guard let self = self, !self.closed, self.socket === socket else { return }
        switch result {
        case .success(let message):
          if case .string(let text) = message { self.read(text) }
          self.listen(socket)
        case .failure:
          // The network changed: join again, the call itself may still be up.
          self.joined = false
          self.socket = nil
          self.retries += 1
          guard self.retries <= 20 else { return }
          DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if self?.socket == nil { self?.connect() }
          }
        }
      }
    }
  }

  private func read(_ text: String) {
    guard let data = text.data(using: .utf8),
          let frame = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          frame["topic"] as? String == topic, let payload = frame["payload"] as? [String: Any] else { return }
    switch frame["event"] as? String {
    case "phx_reply":
      guard payload["status"] as? String == "ok", !joined else { return }
      joined = true
      queue.forEach(broadcast)
      queue = []
      if !announced {
        announced = true
        onReady?()
      }
    case "broadcast":
      guard payload["event"] as? String == "signal", let message = payload["payload"] as? [String: Any],
            message["from"] as? String != me else { return }
      onMessage?(message)
    default:
      break
    }
  }
}
