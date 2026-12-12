import Flutter
import UIKit
import Speech
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var offlineSpeech: OfflineSpeech?
  private var speechChannel: FlutterMethodChannel?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(name: "si.studyorbit/offline_speech", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    speechChannel = channel
    let speech = OfflineSpeech(
      onTranscript: { [weak channel] text in channel?.invokeMethod("partialResult", arguments: text) },
      onListening: { [weak channel] limit in channel?.invokeMethod("listening", arguments: Int(limit)) },
      onProcessing: { [weak channel] in channel?.invokeMethod("processing", arguments: nil) }
    )
    offlineSpeech = speech
    channel.setMethodCallHandler { [weak speech] call, result in
      guard let speech = speech else {
        result(FlutterError(code: "unavailable", message: "Voice input is unavailable. Restart the app and try again.", details: nil)); return
      }
      switch call.method {
      case "recognize": speech.recognize(result)
      case "stop": speech.stop(); result(nil)
      case "cancel": speech.cancel(); result(nil)
      case "openSettings":
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }
}

/// Refuses recognition unless Apple confirms on-device support for this locale.
private final class OfflineSpeech {
  private enum End: String { case stopped, limit, interrupted, engine }
  private static let recordingLimit: TimeInterval = 50 // Apple asks legacy clients to plan for a 60s ceiling.
  private static let finalizationLimit: TimeInterval = 5

  private var engine: AVAudioEngine?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var reply: FlutterResult?
  private var recognizer: SFSpeechRecognizer?
  private var tapped = false
  private var timeout: DispatchWorkItem?
  private var observers: [NSObjectProtocol] = []
  private var sessionID: UUID?
  private var recordingEnd: End?
  private var audioActive = false
  private var lastTranscript = ""
  private let onTranscript: (String) -> Void
  private let onListening: (TimeInterval) -> Void
  private let onProcessing: () -> Void

  init(
    onTranscript: @escaping (String) -> Void,
    onListening: @escaping (TimeInterval) -> Void,
    onProcessing: @escaping () -> Void
  ) {
    self.onTranscript = onTranscript
    self.onListening = onListening
    self.onProcessing = onProcessing
    let center = NotificationCenter.default
    observers = [
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
        self?.endRecording(.interrupted)
      },
      center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
        self?.endRecording(.interrupted)
      },
      center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
        guard let self = self, self.audioActive,
              let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
        self.endRecording(.interrupted)
      },
    ]
  }

  deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
  func recognize(_ result: @escaping FlutterResult) {
    guard reply == nil else { result(FlutterError(code: "busy", message: "Speech recognition is already running.", details: nil)); return }
    reply = result
    let id = UUID()
    sessionID = id
    lastTranscript = ""
    AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
      DispatchQueue.main.async {
        guard let self = self, self.sessionID == id else { return }
        guard granted else {
          self.fail("Microphone access is not allowed. Enable Microphone for this app in Settings.", code: "permission_denied")
          return
        }
        self.start(id)
      }
    }
  }
  private func start(_ id: UUID) {
    SFSpeechRecognizer.requestAuthorization { [weak self] status in
      DispatchQueue.main.async {
        guard let self = self, self.sessionID == id else { return }
        guard status == .authorized else {
          self.fail("Speech recognition is not allowed. Enable Speech Recognition for this app in Settings.", code: "permission_denied")
          return
        }
        self.startRecording(id)
      }
    }
  }

  private func startRecording(_ id: UUID) {
    // Prefer a ready on-device English locale, including the device's regional model.
    let locales = [Locale.current, Locale(identifier: "en-US"), Locale(identifier: "en-GB")]
    guard let recognizer = locales.lazy.filter({ $0.languageCode == "en" })
      .compactMap({ SFSpeechRecognizer(locale: $0) })
      .first(where: { $0.supportsOnDeviceRecognition && $0.isAvailable }) else {
      fail("An English on-device speech model is unavailable. Enable English dictation in Settings > General > Keyboard or type your tasks.", code: "offline_unavailable")
      return
    }
    self.recognizer = recognizer
    do {
      let engine = AVAudioEngine()
      self.engine = engine
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement)
      try session.setActive(true)
      audioActive = true
      let request = SFSpeechAudioBufferRecognitionRequest()
      self.request = request
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate > 0, format.channelCount > 0 else {
        fail("No microphone input is available. Disconnect audio accessories and try again.", code: "microphone_unavailable"); return
      }
      input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
      tapped = true
      startRecognition(request, with: recognizer, id: id)
      engine.prepare()
      try engine.start()
      onListening(Self.recordingLimit)
      deadline(id, after: Self.recordingLimit) { $0.endRecording(.limit) }
    } catch { fail("Unable to start the microphone: \(error.localizedDescription). Check microphone permissions and try again.") }
  }

  private func startRecognition(_ request: SFSpeechAudioBufferRecognitionRequest, with recognizer: SFSpeechRecognizer, id: UUID) {
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.taskHint = .dictation
    task = recognizer.recognitionTask(with: request) { [weak self] response, error in
      DispatchQueue.main.async {
        guard let self = self, self.sessionID == id else { return }
        if let response = response {
          let text = response.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
          if response.isFinal {
            self.deliver(text.isEmpty ? self.lastTranscript : text, final: !text.isEmpty)
            return
          }
          if !text.isEmpty {
            self.lastTranscript = text
            self.onTranscript(text)
          }
        }
        if let error = error {
          let message = "Speech recognition failed: \(error.localizedDescription). Try again or type your tasks."
          if self.recordingEnd != nil || !self.lastTranscript.isEmpty {
            self.deliver(self.lastTranscript, final: false, message: message)
          } else {
            self.fail(message)
          }
        }
      }
    }
  }

  private func deadline(_ id: UUID, after seconds: TimeInterval, perform: @escaping (OfflineSpeech) -> Void) {
    timeout?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, self.sessionID == id else { return }
      perform(self)
    }
    timeout = work
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
  }

  func stop() { endRecording(.stopped) }
  func cancel() { finish(nil) }

  private func endRecording(_ end: End) {
    guard let id = sessionID, recordingEnd == nil else { return }
    recordingEnd = end
    guard let request = request else { deliver("", final: false); return }
    stopMicrophone()
    onProcessing()
    request.endAudio()
    self.request = nil
    deadline(id, after: Self.finalizationLimit) { $0.deliver($0.lastTranscript, final: false) }
  }

  private func stopMicrophone() {
    engine?.stop()
    if tapped {
      engine?.inputNode.removeTap(onBus: 0)
      tapped = false
    }
    engine = nil
    if audioActive {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      audioActive = false
    }
  }

  private func deliver(_ text: String, final: Bool, message: String? = nil) {
    var value = [
      "text": text,
      "quality": final ? "final" : "incomplete",
      "end": (recordingEnd ?? .engine).rawValue,
    ]
    if let message = message { value["message"] = message }
    finish(value)
  }

  private func finish(_ value: Any?) {
    let result = reply
    reply = nil
    sessionID = nil
    recordingEnd = nil
    timeout?.cancel(); timeout = nil
    stopMicrophone()
    request?.endAudio(); request = nil
    task?.cancel(); task = nil
    recognizer = nil
    lastTranscript = ""
    result?(value)
  }

  private func fail(_ message: String, code: String = "offline_speech") {
    finish(FlutterError(code: code, message: message, details: nil))
  }
}

