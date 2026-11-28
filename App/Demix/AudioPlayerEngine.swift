import AVFoundation
import DemixCore
import Foundation

/// Two player nodes fed with the same timeline. Only one is audible at a time,
/// so switching between vocals and accompaniment does not restart playback.
final class AudioPlayerEngine {
  enum Stem {
    case original
    case vocals
    case accompaniment
  }

  private let engine = AVAudioEngine()
  private let vocalsPlayer = AVAudioPlayerNode()
  private let accompanimentPlayer = AVAudioPlayerNode()
  private let vocalsMixer = AVAudioMixerNode()
  private let accompanimentMixer = AVAudioMixerNode()
  private let micMixer = AVAudioMixerNode()
  private let micPlayer = AVAudioPlayerNode()
  private let format: AVAudioFormat
  private let lock = NSLock()
  private var scheduledFrames: Int64 = 0
  private var lastPlayedSeconds: Double = 0
  private var micAttached = false
  private var micPlayerAttached = false
  private var micConverter: AVAudioConverter?
  private var routeObserver: NSObjectProtocol?
  private var configObserver: NSObjectProtocol?
  private var currentStem: Stem = .vocals
  private var micGain: Float = 0.9
  private var micTick = 0
  private var mixTick = 0
  private var accompanimentGain: Float = 1

  private(set) var karaokeEnabled = false
  var onMicLevel: ((Float) -> Void)?
  var onRouteChange: (() -> Void)?

  enum KaraokeError: LocalizedError {
    case noMicrophone

    var errorDescription: String? {
      switch self {
      case .noMicrophone:
        return "找不到可用的麦克风输入（检查耳机/权限）"
      }
    }
  }

  init() throws {
    format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: 44_100,
      channels: 2,
      interleaved: false
    )!

    #if os(iOS)
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .default)
      try session.setActive(true)
    #endif

    engine.attach(vocalsPlayer)
    engine.attach(accompanimentPlayer)
    engine.attach(vocalsMixer)
    engine.attach(accompanimentMixer)

    engine.connect(vocalsPlayer, to: vocalsMixer, format: format)
    engine.connect(accompanimentPlayer, to: accompanimentMixer, format: format)
    engine.connect(vocalsMixer, to: engine.mainMixerNode, format: format)
    engine.connect(accompanimentMixer, to: engine.mainMixerNode, format: format)

    vocalsMixer.outputVolume = 1
    accompanimentMixer.outputVolume = 0

    engine.prepare()
    try engine.start()

    #if os(iOS)
      routeObserver = NotificationCenter.default.addObserver(
        forName: AVAudioSession.routeChangeNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.onRouteChange?()
      }
    #endif

    // Switching to .playAndRecord or attaching the input node stops the
    // engine via this notification; without restarting it, players never
    // render and playback looks frozen.
    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: engine,
      queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      print("[Demix] engine configuration change, running=\(self.engine.isRunning)")
      if self.karaokeEnabled && !self.engine.isRunning {
        do {
          self.engine.prepare()
          try self.engine.start()
          print(
            "[Demix] engine restarted after config change, running=\(self.engine.isRunning)")
        } catch {
          print("[Demix] engine restart failed: \(error.localizedDescription)")
        }
      }
    }
  }

  deinit {
    if let routeObserver {
      NotificationCenter.default.removeObserver(routeObserver)
    }
    if let configObserver {
      NotificationCenter.default.removeObserver(configObserver)
    }
  }

  func schedule(vocals: StereoBuffer, accompaniment: StereoBuffer) {
    guard let vocalBuffer = makePCMBuffer(vocals),
      let accompanimentBuffer = makePCMBuffer(accompaniment)
    else {
      return
    }

    // AVAudioPlayerNode's scheduling methods are thread-safe. Keep them
    // outside our lock: scheduling large offline buffers while holding a
    // lock shared with the UI timer can deadlock if CoreAudio blocks.
    vocalsPlayer.scheduleBuffer(vocalBuffer)
    accompanimentPlayer.scheduleBuffer(accompanimentBuffer)

    lock.lock()
    scheduledFrames += Int64(vocals.frameCount)
    lock.unlock()
  }

  func play() {
    lock.lock()
    if !engine.isRunning {
      do {
        try engine.start()
      } catch {
        print("[Demix] engine restart failed: \(error.localizedDescription)")
      }
    }
    print("[Demix] engine.play running=\(engine.isRunning)")
    if !vocalsPlayer.isPlaying { vocalsPlayer.play() }
    if !accompanimentPlayer.isPlaying { accompanimentPlayer.play() }
    lock.unlock()
  }

  func pause() {
    lock.lock()
    print("[Demix] engine.pause")
    vocalsPlayer.pause()
    accompanimentPlayer.pause()
    lock.unlock()
  }

  func stop() {
    lock.lock()
    vocalsPlayer.stop()
    accompanimentPlayer.stop()
    scheduledFrames = 0
    lastPlayedSeconds = 0
    lock.unlock()
  }

  // MARK: - Karaoke (microphone monitoring)

  var isOutputSpeaker: Bool {
    #if os(iOS)
      return AVAudioSession.sharedInstance().currentRoute.outputs.contains {
        $0.portType == .builtInSpeaker
      }
    #else
      return false
    #endif
  }

  var outputRouteName: String {
    #if os(iOS)
      return AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "—"
    #else
      return "—"
    #endif
  }

  var isBluetoothOutput: Bool {
    #if os(iOS)
      let bluetoothPorts: Set<String> = [
        "BluetoothA2DP", "BluetoothHFP", "BluetoothLE", "BluetoothLEOutput",
      ]
      return AVAudioSession.sharedInstance().currentRoute.outputs.contains {
        bluetoothPorts.contains($0.portType.rawValue)
      }
    #else
      return false
    #endif
  }

  var inputRouteName: String {
    #if os(iOS)
      return AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "—"
    #else
      return "—"
    #endif
  }

  var inputPortType: String {
    #if os(iOS)
      return AVAudioSession.sharedInstance().currentRoute.inputs.first?.portType.rawValue ?? "—"
    #else
      return "—"
    #endif
  }

  var isBluetoothInput: Bool {
    #if os(iOS)
      return inputPortType.hasPrefix("Bluetooth")
    #else
      return false
    #endif
  }

  /// Route output latency reported by AVAudioSession (A2DP/HFP can be
  /// 100–300 ms; wired/built-in is typically single-digit to tens of ms).
  var outputLatencySeconds: Double {
    #if os(iOS)
      return AVAudioSession.sharedInstance().outputLatency
    #else
      return 0
    #endif
  }

  var inputLatencySeconds: Double {
    #if os(iOS)
      return AVAudioSession.sharedInstance().inputLatency
    #else
      return 0
    #endif
  }

  /// Mirrors the microphone into the main mixer. `enabled == false` restores
  /// the plain playback session.
  func setKaraoke(_ enabled: Bool) throws {
    guard enabled != karaokeEnabled else { return }
    let wasPlaying = isPlaying
    if wasPlaying { pause() }

    if enabled {
      try configureSession(recording: true)
      // Mark enabled before touching the graph: attaching the input node can
      // post a configuration change that stops the engine, and the handler is
      // allowed to restart it only while karaoke is enabled.
      karaokeEnabled = true
      do {
        // Rebuild the graph after the session/category change; without this
        // the input node has no format (iOS) or never renders (macOS).
        if engine.isRunning { engine.stop() }
        engine.reset()

        let input = engine.inputNode
        var inputFormat = input.outputFormat(forBus: 0)
        if inputFormat.channelCount == 0 || inputFormat.sampleRate == 0 {
          inputFormat = input.inputFormat(forBus: 0)
        }
        print(
          "[Demix] mic input format: \(inputFormat.channelCount)ch "
            + "\(inputFormat.sampleRate)Hz")
        debugLog(
          "mic input format: \(inputFormat.channelCount)ch \(inputFormat.sampleRate)Hz")
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
          throw KaraokeError.noMicrophone
        }
        if !micAttached {
          engine.attach(micMixer)
          micAttached = true
        }
        if !micPlayerAttached {
          engine.attach(micPlayer)
          micPlayerAttached = true
        }
        // Connecting inputNode straight to a mixer does not pull audio on
        // macOS. Capture with a tap and play the converted buffers instead.
        engine.connect(micPlayer, to: micMixer, format: format)
        engine.connect(micMixer, to: engine.mainMixerNode, format: nil)
        micMixer.outputVolume = micGain
        micConverter = AVAudioConverter(from: inputFormat, to: format)
        installMicMeter(inputFormat: inputFormat)
        engine.prepare()
        try engine.start()
        micPlayer.play()
        #if os(iOS)
          print(
            "[Demix] karaoke in=\(inputRouteName)[\(inputPortType)] "
              + "out=\(outputRouteName) btOut=\(isBluetoothOutput) "
              + "inLat=\(String(format: "%.0f", inputLatencySeconds * 1000))ms "
              + "outLat=\(String(format: "%.0f", outputLatencySeconds * 1000))ms")
        #endif
        debugLog("engine running after enable: \(engine.isRunning)")
      } catch {
        karaokeEnabled = false
        throw error
      }
    } else {
      removeMicMeter()
      if engine.isRunning { engine.stop() }
      engine.reset()
      micPlayer.stop()
      engine.disconnectNodeOutput(micPlayer)
      engine.disconnectNodeOutput(micMixer)
      micConverter = nil
      try configureSession(recording: false)
      karaokeEnabled = false
      engine.prepare()
      try engine.start()
    }

    if wasPlaying { play() }
    onRouteChange?()
  }

  private func configureSession(recording: Bool) throws {
    #if os(iOS)
      let session = AVAudioSession.sharedInstance()
      if recording {
        try session.setCategory(
          .playAndRecord,
          mode: .default,
          options: [.defaultToSpeaker, .allowBluetoothA2DP]
        )
        try session.setPreferredIOBufferDuration(0.005)
      } else {
        try session.setCategory(.playback, mode: .default)
      }
      try session.setActive(true)
    #endif
  }

  private func installMicMeter(inputFormat: AVAudioFormat) {
    let input = engine.inputNode
    input.removeTap(onBus: 0)
    input.installTap(onBus: 0, bufferSize: 512, format: inputFormat) { [weak self] buffer, _ in
      self?.consumeMicBuffer(buffer)
    }
    installMixMeter()
  }

  private func consumeMicBuffer(_ buffer: AVAudioPCMBuffer) {
    if let channels = buffer.floatChannelData {
      let frames = Int(buffer.frameLength)
      let channelCount = max(1, Int(buffer.format.channelCount))
      if frames > 0 {
        var sum: Float = 0
        for channel in 0..<channelCount {
          let samples = channels[channel]
          for frame in 0..<frames {
            let value = samples[frame]
            sum += value * value
          }
        }
        let rms = sqrtf(sum / Float(frames * channelCount))
        let level = min(1, rms * 8)
        onMicLevel?(level)
        if ProcessInfo.processInfo.environment["DEMIX_DEBUG"] == "1" {
          micTick += 1
          if micTick % 24 == 0 {
            let line = String(format: "mic rms=%.5f level=%.3f", rms, level)
            print("[Demix] \(line)")
            debugLog(line)
          }
        }
      }
    }

    guard let converter = micConverter else { return }
    let ratio = format.sampleRate / buffer.format.sampleRate
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
    guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
      return
    }
    var error: NSError?
    var provided = false
    let status = converter.convert(to: converted, error: &error) { _, outStatus in
      if provided {
        outStatus.pointee = .noDataNow
        return nil
      }
      provided = true
      outStatus.pointee = .haveData
      return buffer
    }
    if status == .haveData, converted.frameLength > 0 {
      micPlayer.scheduleBuffer(converted)
    }
    if let error {
      debugLog("mic convert error: \(error.localizedDescription)")
    }
  }

  private func debugLog(_ message: String) {
    guard ProcessInfo.processInfo.environment["DEMIX_DEBUG"] == "1" else { return }
    let path = "/tmp/demix-mic.log"
    guard let data = (message + "\n").data(using: .utf8) else { return }
    if let handle = FileHandle(forWritingAtPath: path) {
      handle.seekToEndOfFile()
      handle.write(data)
      try? handle.close()
    } else {
      try? data.write(to: URL(fileURLWithPath: path))
    }
  }

  private func installMixMeter() {
    guard ProcessInfo.processInfo.environment["DEMIX_DEBUG"] == "1" else { return }
    let mixer = engine.mainMixerNode
    mixer.removeTap(onBus: 0)
    mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
      guard let self, let channels = buffer.floatChannelData else { return }
      let frames = Int(buffer.frameLength)
      let channelCount = max(1, Int(buffer.format.channelCount))
      guard frames > 0 else { return }
      var sum: Float = 0
      for channel in 0..<channelCount {
        let samples = channels[channel]
        for frame in 0..<frames {
          let value = samples[frame]
          sum += value * value
        }
      }
      let rms = sqrtf(sum / Float(frames * channelCount))
      self.mixTick += 1
      if self.mixTick % 24 == 0 {
        let line = String(format: "mix rms=%.5f", rms)
        print("[Demix] \(line)")
        self.debugLog(line)
      }
    }
  }

  private func removeMicMeter() {
    micMixer.removeTap(onBus: 0)
    engine.mainMixerNode.removeTap(onBus: 0)
    engine.inputNode.removeTap(onBus: 0)
    onMicLevel?(0)
  }

  func select(_ stem: Stem) {
    currentStem = stem
    applyStemVolumes()
  }

  func setMicVolume(_ volume: Float) {
    micGain = min(max(volume, 0), 1)
    micMixer.outputVolume = micGain
  }

  func setAccompanimentVolume(_ volume: Float) {
    accompanimentGain = min(max(volume, 0), 1)
    if currentStem == .accompaniment || currentStem == .original {
      accompanimentMixer.outputVolume = accompanimentGain
    }
  }

  private func applyStemVolumes() {
    let vocalsTarget: Float =
      currentStem == .vocals || currentStem == .original ? 1 : 0
    let accompanimentTarget: Float =
      currentStem == .accompaniment || currentStem == .original ? accompanimentGain : 0
    rampVolume(
      vocalsMixer: vocalsTarget,
      accompanimentMixer: accompanimentTarget
    )
  }

  var playedSeconds: Double {
    lock.lock()
    defer { lock.unlock() }
    if let nodeTime = vocalsPlayer.lastRenderTime,
      let playerTime = vocalsPlayer.playerTime(forNodeTime: nodeTime)
    {
      let seconds = Double(playerTime.sampleTime) / format.sampleRate
      if seconds > lastPlayedSeconds { lastPlayedSeconds = seconds }
    }
    return lastPlayedSeconds
  }

  var scheduledSeconds: Double {
    lock.lock()
    defer { lock.unlock() }
    return Double(scheduledFrames) / format.sampleRate
  }

  var isPlaying: Bool {
    lock.lock()
    defer { lock.unlock() }
    return vocalsPlayer.isPlaying
  }

  private func rampVolume(vocalsMixer vocalsTarget: Float, accompanimentMixer accompanimentTarget: Float) {
    let vocalsStart = self.vocalsMixer.outputVolume
    let accompanimentStart = self.accompanimentMixer.outputVolume
    Task { @MainActor [weak self] in
      guard let self else { return }
      let steps = 10
      for step in 1...steps {
        let fraction = Float(step) / Float(steps)
        self.vocalsMixer.outputVolume = vocalsStart + (vocalsTarget - vocalsStart) * fraction
        self.accompanimentMixer.outputVolume =
          accompanimentStart + (accompanimentTarget - accompanimentStart) * fraction
        try? await Task.sleep(nanoseconds: 4_000_000)
      }
    }
  }

  private func makePCMBuffer(_ buffer: StereoBuffer) -> AVAudioPCMBuffer? {
    guard
      let pcm = AVAudioPCMBuffer(
        pcmFormat: format,
        frameCapacity: AVAudioFrameCount(buffer.frameCount)
      ),
      let channels = pcm.floatChannelData
    else {
      return nil
    }

    pcm.frameLength = AVAudioFrameCount(buffer.frameCount)
    buffer.left.withUnsafeBufferPointer { source in
      guard let base = source.baseAddress else { return }
      channels[0].update(from: base, count: buffer.frameCount)
    }
    buffer.right.withUnsafeBufferPointer { source in
      guard let base = source.baseAddress else { return }
      channels[1].update(from: base, count: buffer.frameCount)
    }
    return pcm
  }
}
