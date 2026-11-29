import AVFoundation
import UIKit
import Flutter
import UserNotifications            // ← مهم لإشعارات iOS
import flutter_local_notifications  // ← مهم لتهيئة البلجن

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {

    // خلّي مركز الإشعارات يمرّر إشعارات الـ foreground للتطبيق
    UNUserNotificationCenter.current().delegate = self

    // (اختياري) لو بتستخدم scheduling/isolates مع الإشعارات
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }

    GeneratedPluginRegistrant.register(with: self)
    // «كابتن أيوب على الخط»: live voice call audio (CallAudio below).
    if let registrar = self.registrar(forPlugin: "GoalMasterCallAudio") {
      CallAudio.register(messenger: registrar.messenger())
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

/// «كابتن أيوب على الخط» — the live call audio (see lib/features/voice/call_audio.dart), ported from FaceCar /
/// Otlob's «فريق أطلب» (VOICE-CALLS-HOWTO §5).
///
/// One AVAudioEngine with voice processing (Apple's echo canceller + noise
/// suppression) both records the customer (16 kHz mono PCM16, sent to Dart
/// frame by frame) and plays the agent (24 kHz mono PCM16 from Dart). Because
/// the agent is played through the SAME voice-processing unit, the echo
/// canceller removes it from the mic, so the customer can interrupt by simply
/// speaking, even on the loudspeaker. Session: playAndRecord / voiceChat with
/// Bluetooth; UIBackgroundModes `audio` keeps the call alive in the background.
/// Audio is only streamed to Dart while a call runs; nothing is stored.
final class CallAudio: NSObject, FlutterStreamHandler {
  static let shared = CallAudio()

  private var sink: FlutterEventSink?
  private var engine: AVAudioEngine?
  private var player: AVAudioPlayerNode?
  /// Room tone under the voice (unused for now) — a second node on the SAME engine, so the echo canceller hears it too.
  private var ambience: AVAudioPlayerNode?
  private var ambienceBuffer: AVAudioPCMBuffer?
  /// The ringback as one looping buffer (tone + pause) on its own node: a route change that restarts the engine
  /// drops whatever was scheduled, so the loop is scheduled again by restart() and the rings never go silent.
  private var ringer: AVAudioPlayerNode?
  private var ringBuffer: AVAudioPCMBuffer?
  private var converter: AVAudioConverter?
  /// Round 2: a call starts on the EARPIECE, like a phone call (on the loudspeaker the mic heard Captain Ayoub's own
  /// voice); the screen turns off at the ear (proximity monitoring), the loudspeaker is one tap away.
  private var speaker = false
  private var observers: [NSObjectProtocol] = []
  private let micFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
  private let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!

  static func register(messenger: FlutterBinaryMessenger) {
    let methods = FlutterMethodChannel(name: "goal_master/call_audio", binaryMessenger: messenger)
    let events = FlutterEventChannel(name: "goal_master/call_audio/events", binaryMessenger: messenger)
    events.setStreamHandler(shared)
    methods.setMethodCallHandler { call, result in shared.handle(call, result) }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "start":
      do {
        try start(speaker: args["speaker"] as? Bool ?? false)
        result(nil)
      } catch {
        stop()
        result(FlutterError(code: "audio_start", message: "\(error)", details: nil))
      }
    case "play":
      if let data = (args["bytes"] as? FlutterStandardTypedData)?.data { play(data) }
      result(nil)
    case "flush":
      flush()
      result(nil)
    case "setAmbience":
      if let data = (args["bytes"] as? FlutterStandardTypedData)?.data {
        setAmbience(data, gain: (args["gain"] as? NSNumber)?.floatValue ?? 0.04)
      }
      result(nil)
    case "startRing":
      if let data = (args["bytes"] as? FlutterStandardTypedData)?.data { startRing(data) }
      result(nil)
    case "stopRing":
      stopRing()
      result(nil)
    case "stopAmbience":
      ambienceBuffer = nil
      ambience?.stop()
      result(nil)
    case "setSpeaker":
      speaker = args["on"] as? Bool ?? false
      applyRoute(force: true)
      emitRoute()
      result(nil)
    case "stop":
      stop()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(speaker: Bool) throws {
    stop()
    self.speaker = speaker
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
    try? session.setPreferredIOBufferDuration(0.02)
    try session.setActive(true)
    // The loudspeaker BEFORE the engine starts: switching it after makes the engine stop and restart right
    // when the first rings play, and they were lost (HOWTO pitfall 2).
    applyRoute(force: false)

    let engine = AVAudioEngine()
    let input = engine.inputNode
    // VoiceProcessingIO (Apple's echo canceller + noise suppression + AGC) BEFORE the graph is built and the engine
    // starts: enabling it later leaves the mic without echo cancellation. The output node shares the same unit, so
    // everything played below is what the canceller subtracts.
    try input.setVoiceProcessingEnabled(true)
    configureVoiceProcessing(input)
    let player = AVAudioPlayerNode()
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: playFormat)
    let ambience = AVAudioPlayerNode()
    engine.attach(ambience)
    engine.connect(ambience, to: engine.mainMixerNode, format: playFormat)
    let ringer = AVAudioPlayerNode()
    engine.attach(ringer)
    engine.connect(ringer, to: engine.mainMixerNode, format: playFormat)

    let inFormat = input.outputFormat(forBus: 0)
    guard inFormat.sampleRate > 0, inFormat.channelCount > 0, let converter = AVAudioConverter(from: inFormat, to: micFormat) else {
      throw NSError(domain: "CallAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "No usable microphone format"])
    }
    converter.downmix = true
    self.converter = converter
    input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
      self?.send(buffer)
    }
    tapFormat = inFormat
    engine.prepare()
    try engine.start()
    player.play()
    self.engine = engine
    self.player = player
    self.ambience = ambience
    self.ringer = ringer
    applyRoute(force: false)
    observe(session: session, engine: engine)
    NSLog("[CallAudio] started: voice processing %@, mode %@, route %@", input.isVoiceProcessingEnabled ? "on" : "OFF",
          session.mode.rawValue, session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ","))
    emitRoute()
  }

  private var tapFormat: AVAudioFormat?

  /// Echo cancellation on, never bypassed, with Apple's voice AGC (lifts a quiet voice on the earpiece too).
  private func configureVoiceProcessing(_ input: AVAudioInputNode) {
    input.isVoiceProcessingBypassed = false
    input.isVoiceProcessingAGCEnabled = true
  }

  /// True when the call's voice comes out of the phone's own loudspeaker right now.
  private var onLoudspeaker: Bool {
    AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
  }

  /// Tells Dart the real route (the echo gate is stricter on the loudspeaker) and keeps the proximity sensor on only
  /// while the voice is at the ear (earpiece): the screen goes dark against the cheek, like a phone call.
  private func emitRoute() {
    let loud = onLoudspeaker
    let ear = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInReceiver }
    DispatchQueue.main.async {
      UIDevice.current.isProximityMonitoringEnabled = ear && self.engine != nil
    }
    emit(["type": "route", "speaker": loud])
  }

  private func observe(session: AVAudioSession, engine: AVAudioEngine) {
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
      guard let self = self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
      if type == .began {
        self.emit(["type": "interrupted"])
      } else {
        try? AVAudioSession.sharedInstance().setActive(true)
        self.restart()
        self.emit(["type": "resumed"])
      }
    })
    // A route change (headset, Bluetooth, speaker) stops the engine: start it again.
    observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
      NSLog("[CallAudio] engine configuration changed: restarting")
      self?.restart()
      self?.emitRoute()
    })
    observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] _ in
      self?.emitRoute()
    })
  }

  private func restart() {
    guard let engine = engine, let player = player else { return }
    if !engine.isRunning {
      let input = engine.inputNode
      // The voice processing must still be on after the route change / interruption (it is per engine, and only
      // settable while stopped): re-enable it before the engine starts again.
      if !input.isVoiceProcessingEnabled {
        NSLog("[CallAudio] voice processing was off after a restart: enabling it again")
        try? input.setVoiceProcessingEnabled(true)
      }
      configureVoiceProcessing(input)
      // A new route may bring a new mic format (Bluetooth HFP is 16 kHz): the tap and the converter follow it.
      let inFormat = input.outputFormat(forBus: 0)
      if inFormat.sampleRate > 0, inFormat.channelCount > 0, tapFormat.map({ $0 != inFormat }) ?? true,
         let converter = AVAudioConverter(from: inFormat, to: micFormat) {
        converter.downmix = true
        input.removeTap(onBus: 0)
        self.converter = converter
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
          self?.send(buffer)
        }
        tapFormat = inFormat
      }
      engine.prepare()
      try? engine.start()
    }
    if !player.isPlaying { player.play() }
    if let ambience = ambience, let loop = ambienceBuffer, !ambience.isPlaying {
      ambience.scheduleBuffer(loop, at: nil, options: .loops, completionHandler: nil)
      ambience.play()
    }
    if let ringer = ringer, let loop = ringBuffer, !ringer.isPlaying {
      ringer.stop()
      ringer.scheduleBuffer(loop, at: nil, options: .loops, completionHandler: nil)
      ringer.play()
    }
  }

  private func startRing(_ data: Foundation.Data) {
    guard let loop = floatBuffer(data) else { return }
    ringBuffer = loop
    if engine?.isRunning != true { restart() }
    guard let ringer = ringer, engine?.isRunning == true else { return }
    ringer.stop()
    ringer.scheduleBuffer(loop, at: nil, options: .loops, completionHandler: nil)
    ringer.play()
  }

  private func stopRing() {
    ringBuffer = nil
    ringer?.stop()
  }

  private func setAmbience(_ data: Foundation.Data, gain: Float) {
    guard let ambience = ambience, engine?.isRunning == true, let loop = floatBuffer(data) else { return }
    ambience.stop()
    ambienceBuffer = loop
    ambience.volume = max(0, min(1, gain))
    ambience.scheduleBuffer(loop, at: nil, options: .loops, completionHandler: nil)
    ambience.play()
  }

  /// 24 kHz mono PCM16 little-endian → a float buffer in the engine's playback format.
  private func floatBuffer(_ data: Foundation.Data) -> AVAudioPCMBuffer? {
    let n = data.count / 2
    guard n > 0, let buffer = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: AVAudioFrameCount(n)),
          let dst = buffer.floatChannelData?[0] else { return nil }
    buffer.frameLength = AVAudioFrameCount(n)
    data.withUnsafeBytes { raw in
      for i in 0..<n {
        dst[i] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
      }
    }
    return buffer
  }

  private func applyRoute(force: Bool) {
    let session = AVAudioSession.sharedInstance()
    if speaker && !force {
      // A headset or Bluetooth device in use wins over the default loudspeaker.
      let external: [AVAudioSession.Port] = [.headphones, .bluetoothHFP, .bluetoothA2DP, .bluetoothLE, .usbAudio, .carAudio]
      if session.currentRoute.outputs.contains(where: { external.contains($0.portType) }) { return }
    }
    try? session.overrideOutputAudioPort(speaker ? .speaker : .none)
  }

  private func send(_ buffer: AVAudioPCMBuffer) {
    guard let converter = converter, buffer.frameLength > 0 else { return }
    let ratio = micFormat.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
    guard let out = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: capacity) else { return }
    var fed = false
    var error: NSError?
    let status = converter.convert(to: out, error: &error) { _, inputStatus in
      if fed {
        inputStatus.pointee = .noDataNow
        return nil
      }
      fed = true
      inputStatus.pointee = .haveData
      return buffer
    }
    guard status != .error, out.frameLength > 0, let channel = out.int16ChannelData else { return }
    let data = Foundation.Data(bytes: channel[0], count: Int(out.frameLength) * 2)
    DispatchQueue.main.async { [weak self] in
      self?.sink?(FlutterStandardTypedData(bytes: data))
    }
  }

  private func play(_ data: Foundation.Data) {
    // A route change may have stopped the engine a moment ago: start it again rather than drop the sound.
    if engine?.isRunning != true {
      NSLog("[CallAudio] play while the engine was stopped: restarting")
      restart()
    }
    guard let player = player, engine?.isRunning == true, let buffer = floatBuffer(data) else {
      NSLog("[CallAudio] dropped %d bytes (engine not running)", data.count)
      return
    }
    player.scheduleBuffer(buffer, completionHandler: nil)
    if !player.isPlaying { player.play() }
  }

  private func flush() {
    guard let player = player else { return }
    player.stop() // drops everything scheduled
    player.play()
  }

  private func emit(_ event: [String: Any]) {
    sink?(event)
  }

  private func stop() {
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers.removeAll()
    guard let engine = engine else { return }
    engine.inputNode.removeTap(onBus: 0)
    player?.stop()
    ambience?.stop()
    ambience = nil
    ambienceBuffer = nil
    ringer?.stop()
    ringer = nil
    ringBuffer = nil
    engine.stop()
    try? engine.inputNode.setVoiceProcessingEnabled(false)
    tapFormat = nil
    DispatchQueue.main.async { UIDevice.current.isProximityMonitoringEnabled = false }
    self.engine = nil
    player = nil
    converter = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
