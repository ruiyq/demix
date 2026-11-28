import AVFoundation
import Combine
import DemixCore
import Foundation

final class PlayerModel: ObservableObject {
  enum OutputStem: String, Hashable {
    case original
    case vocals
    case accompaniment

    var engineStem: AudioPlayerEngine.Stem {
      switch self {
      case .original: return .original
      case .vocals: return .vocals
      case .accompaniment: return .accompaniment
      }
    }
  }

  enum ChunkWindow: Double, CaseIterable, Identifiable {
    case lowLatency = 5.92
    case balanced = 12

    var id: Double { rawValue }

    var title: String {
      switch self {
      case .lowLatency: return "5.92 s"
      case .balanced: return "12 s"
      }
    }

    var detail: String {
      switch self {
      case .lowLatency: return "起播快，算力开销大"
      case .balanced: return "更流畅，起播稍慢"
      }
    }
  }

  @Published var fileName: String?
  @Published var duration: Double = 0
  @Published var progress: Double = 0
  @Published var isPreparing = false
  @Published var isPlaying = false
  @Published var isBuffering = false
  @Published var bufferedSeconds: Double = 0
  @Published var stats = ProcessingStats()
  @Published var lastError: String?
  @Published var selectedStem: OutputStem = .vocals
  @Published var selectedModel: SeparationModelChoice
  @Published var chunkWindow: ChunkWindow = .lowLatency
  @Published var preRender = false
  @Published var providerInfo = "—"
  @Published var isReady = false
  @Published var modelMissing = false
  @Published var karaokeEnabled = false
  @Published var karaokeUsesSpeaker = false
  @Published var karaokeUsesBluetooth = false
  @Published var karaokeRouteName = "—"
  @Published var karaokeInputRouteName = "—"
  @Published var karaokeUsesBluetoothInput = false
  @Published var karaokeOutputLatency: Double = 0
  @Published var karaokeInputLatency: Double = 0
  @Published var micLevel: Float = 0
  @Published var micVolume: Float {
    didSet {
      engine?.setMicVolume(micVolume)
      UserDefaults.standard.set(micVolume, forKey: "karaoke.micVolume")
    }
  }
  @Published var outputVolume: Float {
    didSet {
      engine?.setOutputVolume(outputVolume)
      UserDefaults.standard.set(outputVolume, forKey: "output.volume")
    }
  }

  /// The model-output slider follows the selected stem. It is not a karaoke
  /// setting: original/vocals/accompaniment all use it, and it stays visible.
  var outputVolumeTitle: String {
    switch selectedStem {
    case .original: return "原声"
    case .vocals: return "人声"
    case .accompaniment: return "伴奏"
    }
  }

  var outputVolumeIcon: String {
    switch selectedStem {
    case .original: return "waveform"
    case .vocals: return "mic.fill"
    case .accompaniment: return "music.note"
    }
  }

  private let engine: AudioPlayerEngine?
  private let engineError: String?
  private let producerQueue = DispatchQueue(label: "demix.producer", qos: .userInitiated)
  private let stateLock = NSLock()
  private let statsRecorder = StatsRecorder()

  private var backend: (any SeparationBackend)?
  private var backendChoice: SeparationModelChoice?
  private var source: StereoBuffer?
  private var timer: Timer?
  private var runToken = UUID()
  private var cancelled = true
  private var producerFinished = true
  private var startedPlayback = false

  init() {
    do {
      engine = try AudioPlayerEngine()
      engineError = nil
    } catch {
      engine = nil
      engineError = "音频引擎启动失败：\(error.localizedDescription)"
    }

    let defaults = UserDefaults.standard
    micVolume = defaults.object(forKey: "karaoke.micVolume") as? Float ?? 0.9
    outputVolume =
      defaults.object(forKey: "output.volume") as? Float
      ?? defaults.object(forKey: "karaoke.accompanimentVolume") as? Float
      ?? 1.0

    let environment = ProcessInfo.processInfo.environment
    if let value = environment["DEMIX_MIC_VOLUME"], let volume = Float(value) {
      micVolume = volume
    }
    if let value = environment["DEMIX_OUTPUT_VOLUME"] ?? environment["DEMIX_ACC_VOLUME"],
      let volume = Float(value)
    {
      outputVolume = volume
    }

    let available = SeparationModelChoice.available
    selectedModel = available.first(where: { $0 == .uvr }) ?? available.first ?? .uvr
    // Dev hook for on-device A/B runs: DEMIX_MODEL=spleeter
    if let requested = ProcessInfo.processInfo.environment["DEMIX_MODEL"],
      let match = available.first(where: { $0.rawValue == requested.lowercased() })
    {
      selectedModel = match
    }
    modelMissing = available.isEmpty

    engine?.setMicVolume(micVolume)
    engine?.setOutputVolume(outputVolume)

    if let requested = ProcessInfo.processInfo.environment["DEMIX_STEM"],
      let stem = OutputStem(rawValue: requested)
    {
      selectedStem = stem
      engine?.select(stem.engineStem)
      print("[Demix] stem=\(stem.rawValue) (env)")
    }

    engine?.onMicLevel = { [weak self] level in
      guard let self else { return }
      DispatchQueue.main.async { self.micLevel = level }
    }
    engine?.onRouteChange = { [weak self] in
      guard let self else { return }
      DispatchQueue.main.async {
        self.karaokeUsesSpeaker = self.karaokeEnabled && (self.engine?.isOutputSpeaker ?? false)
        self.karaokeUsesBluetooth = self.karaokeEnabled && (self.engine?.isBluetoothOutput ?? false)
        self.karaokeRouteName = self.engine?.outputRouteName ?? "—"
        self.karaokeInputRouteName = self.engine?.inputRouteName ?? "—"
        self.karaokeUsesBluetoothInput = self.karaokeEnabled
          && (self.engine?.isBluetoothInput ?? false)
        self.karaokeOutputLatency = self.engine?.outputLatencySeconds ?? 0
        self.karaokeInputLatency = self.engine?.inputLatencySeconds ?? 0
      }
    }

    if ProcessInfo.processInfo.environment["DEMIX_KARAOKE"] == "1" {
      DispatchQueue.main.async { [weak self] in self?.setKaraoke(true) }
    }
  }

  var canPlay: Bool {
    source != nil && isReady && engine != nil
  }

  var bufferedAheadText: String {
    String(format: "%.1f s", bufferedSeconds)
  }

  var algorithmWindowText: String {
    switch selectedModel {
    case .uvr:
      return "5.92 s / 步进 4.44 s"
    case .htdemucs:
      return "10.00 s / 步进 9.00 s"
    case .spleeter:
      return String(
        format: "%.2f s / 步进 %.2f s",
        chunkWindow.rawValue,
        chunkWindow.rawValue * 0.75
      )
    }
  }

  var fixedWindowText: String? {
    switch selectedModel {
    case .uvr:
      return "5.92 s 窗口 / 4.44 s 步进（固定）"
    case .htdemucs:
      return "10.00 s 窗口 / 9.00 s 步进（固定）"
    case .spleeter:
      return nil
    }
  }

  var isHTDemucs: Bool { selectedModel == .htdemucs }

  var karaokeLatencyText: String {
    let inMs = Int((karaokeInputLatency * 1000).rounded())
    let outMs = Int((karaokeOutputLatency * 1000).rounded())
    return
      "输入：\(karaokeInputRouteName) · 输出：\(karaokeRouteName) · "
      + "in \(inMs) ms / out \(outMs) ms"
  }

  var missingModelHint: String {
    selectedModel == .htdemucs
      ? "bash scripts/download_htdemucs.sh"
      : "bash scripts/download_models.sh"
  }

  // MARK: - Song loading

  func load(url: URL) {
    stop()
    lastError = nil
    isPreparing = true
    let didAccess = url.startAccessingSecurityScopedResource()

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self else { return }
      defer {
        if didAccess { url.stopAccessingSecurityScopedResource() }
      }

      do {
        let temporary = FileManager.default.temporaryDirectory
          .appendingPathComponent("demix-\(UUID().uuidString)-\(url.lastPathComponent)")
        try? FileManager.default.removeItem(at: temporary)
        let readURL: URL
        do {
          try FileManager.default.copyItem(at: url, to: temporary)
          readURL = temporary
        } catch {
          readURL = url
        }

        let buffer = try AudioFileIO.load(url: readURL)
        DispatchQueue.main.async {
          self.source = buffer
          self.fileName = url.lastPathComponent
          self.duration = buffer.duration
          self.progress = 0
          self.isPreparing = false
          self.ensureBackend(for: self.selectedModel)
        }
      } catch {
        DispatchQueue.main.async {
          self.isPreparing = false
          self.lastError = error.localizedDescription
        }
      }
    }
  }

  // MARK: - Backend

  func ensureBackend(for choice: SeparationModelChoice) {
    if backendChoice == choice, backend != nil {
      isReady = true
      return
    }

    switch choice {
    case .uvr:
      guard choice.uvrModelURL != nil else {
        modelMissing = true
        isReady = false
        providerInfo = "模型未下载"
        return
      }
    case .spleeter:
      guard choice.sherpaModel != nil else {
        modelMissing = true
        isReady = false
        providerInfo = "模型未下载"
        return
      }
    case .htdemucs:
      var supported = false
      if #available(iOS 17.0, macOS 14.0, *) {
        supported = choice.htdemucsModelURL != nil
      }
      guard supported else {
        modelMissing = true
        isReady = false
        providerInfo = "模型未下载"
        return
      }
    }

    modelMissing = false
    isPreparing = true
    isReady = false
    providerInfo = "加载模型…"
    let threads = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 1))

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self else { return }
      do {
        let backend: any SeparationBackend
        switch choice {
        case .uvr:
          guard let url = choice.uvrModelURL else {
            throw SeparationError.modelMissing("UVR_MDXNET_3_9662.onnx")
          }
          backend = try MDXDirectBackend(modelURL: url)
        case .spleeter:
          guard let model = choice.sherpaModel else {
            throw SeparationError.modelMissing(choice.title)
          }
          backend = try SherpaBackend(
            model: model,
            numThreads: threads,
            // Dev hook: DEMIX_PROVIDER=coreml to test the CoreML EP.
            preferredProvider: ProcessInfo.processInfo.environment["DEMIX_PROVIDER"] ?? "cpu",
            debug: true
          )
        case .htdemucs:
          guard #available(iOS 17.0, macOS 14.0, *) else {
            throw SeparationError.engineInitializationFailed(
              "HTDemucs 需要 iOS 17 / macOS 14 以上")
          }
          guard let url = choice.htdemucsModelURL else {
            throw SeparationError.modelMissing(
              "HTDemucs_CoreML_FP16.mlpackage")
          }
          backend = try CoreMLDemucsBackend(modelURL: url)
        }

        DispatchQueue.main.async {
          self.backend = backend
          self.backendChoice = choice
          let suffix: String
          switch choice {
          case .uvr: suffix = ""
          case .spleeter: suffix = " · \(threads) 线程"
          case .htdemucs: suffix = ""
          }
          self.providerInfo = "\(choice.title) · \(backend.providerDescription)\(suffix)"
          self.isPreparing = false
          self.isReady = true
          print(
            "[Demix] backend ready: \(choice.title), "
              + "provider=\(backend.providerDescription)\(suffix)")
        }
      } catch {
        DispatchQueue.main.async {
          self.backend = nil
          self.backendChoice = nil
          self.isPreparing = false
          self.isReady = false
          self.lastError = error.localizedDescription
        }
      }
    }
  }

  func selectModel(_ choice: SeparationModelChoice) {
    guard choice != selectedModel else { return }
    stop()
    selectedModel = choice
    backend = nil
    backendChoice = nil
    isReady = false
    ensureBackend(for: choice)
  }

  // MARK: - Transport

  func togglePlay() {
    if isBuffering { return }
    if isPlaying {
      pause()
      return
    }

    if startedPlayback && !producerFinished {
      engine?.play()
      isPlaying = true
      isBuffering = false
      startTimer()
      return
    }

    startPlayback()
  }

  func pause() {
    guard startedPlayback else { return }
    engine?.pause()
    isPlaying = false
    timer?.invalidate()
    timer = nil
  }

  func stop() {
    stateLock.lock()
    cancelled = true
    runToken = UUID()
    stateLock.unlock()

    engine?.stop()
    timer?.invalidate()
    timer = nil
    statsRecorder.reset()

    isPlaying = false
    isBuffering = false
    startedPlayback = false
    producerFinished = true
    progress = 0
    bufferedSeconds = 0
    stats = ProcessingStats()
  }

  func selectStem(_ stem: OutputStem) {
    selectedStem = stem
    print("[Demix] stem=\(stem.rawValue)")
    engine?.select(stem.engineStem)
  }

  // MARK: - Karaoke

  func setKaraoke(_ enabled: Bool) {
    guard enabled != karaokeEnabled else { return }
    guard let engine else {
      lastError = engineError ?? "音频引擎不可用"
      return
    }

    guard enabled else {
      do {
        try engine.setKaraoke(false)
        karaokeEnabled = false
        karaokeUsesSpeaker = false
        karaokeUsesBluetooth = false
        karaokeRouteName = "—"
        karaokeInputRouteName = "—"
        karaokeUsesBluetoothInput = false
        karaokeOutputLatency = 0
        karaokeInputLatency = 0
        micLevel = 0
      } catch {
        lastError = "关闭麦克风失败：\(error.localizedDescription)"
      }
      return
    }

    #if os(iOS)
      if #available(iOS 17.0, *) {
        print(
          "[Demix] mic permission before request: "
            + "\(AVAudioApplication.shared.recordPermission.rawValue)")
      }
    #endif

    requestMicrophonePermission { [weak self] granted in
      DispatchQueue.main.async {
        guard let self else { return }
        guard granted else {
          self.lastError = "没有麦克风权限：设置 → 隐私与安全性 → 麦克风 → Demix"
          return
        }
        do {
          self.stop()
          try engine.setKaraoke(true)
          engine.setMicVolume(self.micVolume)
          engine.setOutputVolume(self.outputVolume)
          self.karaokeEnabled = true
          self.karaokeUsesSpeaker = engine.isOutputSpeaker
          self.karaokeUsesBluetooth = engine.isBluetoothOutput
          self.karaokeRouteName = engine.outputRouteName
          self.karaokeInputRouteName = engine.inputRouteName
          self.karaokeUsesBluetoothInput = engine.isBluetoothInput
          self.karaokeOutputLatency = engine.outputLatencySeconds
          self.karaokeInputLatency = engine.inputLatencySeconds
          // Karaoke means the user sings the melody: default to the bed.
          self.selectedStem = .accompaniment
          engine.select(.accompaniment)
          print(
            "[Demix] karaoke enabled, route=\(engine.outputRouteName) "
              + "bt=\(engine.isBluetoothOutput) "
              + "out=\(String(format: "%.0f", engine.outputLatencySeconds * 1000))ms")
        } catch {
          self.lastError = "麦克风启动失败：\(error.localizedDescription)"
        }
      }
    }
  }

  private func requestMicrophonePermission(_ completion: @escaping (Bool) -> Void) {
    #if os(iOS)
      if #available(iOS 17.0, *) {
        AVAudioApplication.requestRecordPermission { granted in completion(granted) }
      } else {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
          completion(granted)
        }
      }
    #else
      completion(true)
    #endif
  }

  // MARK: - Pipeline

  private func startPlayback() {
    guard let source, let backend, let engine else {
      lastError = engineError ?? "音频引擎不可用"
      return
    }

    stop()
    stateLock.lock()
    cancelled = false
    runToken = UUID()
    let token = runToken
    stateLock.unlock()

    producerFinished = false
    startedPlayback = false
    isPlaying = false
    isBuffering = true
    lastError = nil
    statsRecorder.reset()

    let chunkFrames =
      backend.preferredChunkFrames
      ?? Int((chunkWindow.rawValue * 44_100).rounded())
    let overlapFrames = backend.preferredOverlapFrames ?? chunkFrames / 4
    let separator = ChunkedSeparator(
      backend: backend,
      chunkFrames: chunkFrames,
      overlapFrames: overlapFrames
    )
    let preRender = self.preRender || !backend.supportsStreaming
    let prebuffer = min(
      backend.preferredPrebufferSteps * separator.stepSeconds,
      max(separator.stepSeconds, source.duration)
    )
    print(
      "[Demix] starting: duration=\(String(format: "%.1f", source.duration))s "
        + "window=\(String(format: "%.2f", separator.chunkSeconds))s "
        + "prebuffer=\(String(format: "%.2f", prebuffer))s preRender=\(preRender)"
    )
    startTimer()

    producerQueue.async { [weak self] in
      guard let self else { return }
      var preRenderVocals: [StereoBuffer] = []
      var preRenderAccompaniment: [StereoBuffer] = []

      do {
        try separator.run(
          source: source,
          shouldCancel: { self.isCancelled(token: token) }
        ) { chunk in
          guard !self.isCancelled(token: token) else { return }
          let processed =
            Double(chunk.startFrame + chunk.vocals.frameCount) / Double(source.frameCount)
          self.statsRecorder.record(chunk: chunk, progress: processed)
          print(
            String(
              format: "[Demix] chunk @ %.2fs emit=%.2fs infer=%.3fs",
              Double(chunk.startFrame) / 44_100,
              chunk.duration,
              chunk.inferenceSeconds))

          if preRender {
            preRenderVocals.append(chunk.vocals)
            preRenderAccompaniment.append(chunk.accompaniment)
          } else {
            engine.schedule(vocals: chunk.vocals, accompaniment: chunk.accompaniment)
            if !self.startedPlayback && engine.scheduledSeconds >= prebuffer {
              self.startedPlayback = true
              engine.play()
              DispatchQueue.main.async {
                self.isPlaying = true
                self.isBuffering = false
                print("[Demix] playback started, buffered=\(String(format: "%.1f", engine.scheduledSeconds))s")
              }
            }
            self.waitForBackpressure(token: token, engine: engine)
          }
        }

        guard !self.isCancelled(token: token) else { return }

        if preRender {
          var vocals = StereoBufferAssembler.concatenate(preRenderVocals)
          var accompaniment = StereoBufferAssembler.concatenate(preRenderAccompaniment)

          // HTDemucs stems can peak above full scale when summed. Scale both
          // stems by one common gain so A/B stays balanced and playback does
          // not clip.
          let peak = max(vocals.peak, accompaniment.peak)
          if peak > 0.98 {
            let gain = 0.98 / peak
            vocals = vocals.scaled(by: gain)
            accompaniment = accompaniment.scaled(by: gain)
            print("[Demix] preRender gain=\(String(format: "%.3f", gain)) peak=\(String(format: "%.3f", peak))")
          }
          schedulePreRendered(
            vocals: vocals,
            accompaniment: accompaniment,
            engine: engine
          )
        }

        engine.play()
        DispatchQueue.main.async {
          self.startedPlayback = true
          self.producerFinished = true
          self.isPlaying = true
          self.isBuffering = false
          self.stats = self.statsRecorder.snapshot()
          print("[Demix] producer finished")
        }
      } catch {
        DispatchQueue.main.async {
          self.producerFinished = true
          self.isBuffering = false
          self.lastError = error.localizedDescription
          print("[Demix] producer error: \(error.localizedDescription)")
        }
      }
    }
  }

  /// Schedules pre-rendered stems in ~5 s slices. A single multi-minute
  /// AVAudioPlayerNode buffer makes CoreAudio's internal scheduling very
  /// heavy and, in practice, can stall on macOS.
  private func schedulePreRendered(
    vocals: StereoBuffer,
    accompaniment: StereoBuffer,
    engine: AudioPlayerEngine
  ) {
    let sliceFrames = 44_100 * 5
    var offset = 0
    while offset < vocals.frameCount {
      let end = min(offset + sliceFrames, vocals.frameCount)
      engine.schedule(
        vocals: vocals.slice(offset..<end),
        accompaniment: accompaniment.slice(offset..<end)
      )
      offset = end
    }
    print("[Demix] scheduled pre-rendered stems in slices of \(sliceFrames) frames")
  }

  private func waitForBackpressure(token: UUID, engine: AudioPlayerEngine) {
    while !isCancelled(token: token) && engine.scheduledSeconds - engine.playedSeconds > 60 {
      Thread.sleep(forTimeInterval: 0.2)
    }
  }

  private func isCancelled(token: UUID) -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return cancelled || runToken != token
  }

  // MARK: - UI refresh

  private func startTimer() {
    timer?.invalidate()
    let debug = ProcessInfo.processInfo.environment["DEMIX_DEBUG"] == "1"
    var tick = 0
    timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
      guard let self, let engine else { return }
      let played = engine.playedSeconds
      let scheduled = engine.scheduledSeconds
      tick += 1
      if debug && tick % 8 == 0 {
        print(
          String(
            format:
              "[Demix] t played=%.2f sched=%.2f buf=%.2f playing=%d buffering=%d started=%d finished=%d",
            played, scheduled, self.bufferedSeconds,
            self.isPlaying ? 1 : 0, self.isBuffering ? 1 : 0,
            self.startedPlayback ? 1 : 0, self.producerFinished ? 1 : 0))
      }

      if self.duration > 0 {
        self.progress = min(1, played / self.duration)
      }
      self.bufferedSeconds = max(0, scheduled - played)
      self.stats = self.statsRecorder.snapshot()

      if self.producerFinished && self.startedPlayback && played >= self.duration - 0.08 {
        self.isPlaying = false
        self.timer?.invalidate()
        self.timer = nil
        return
      }

      if self.isPlaying && !self.producerFinished && self.bufferedSeconds < 0.15 {
        engine.pause()
        self.isPlaying = false
        self.isBuffering = true
      } else if self.isBuffering && self.startedPlayback && self.bufferedSeconds >= 1.0 {
        engine.play()
        self.isPlaying = true
        self.isBuffering = false
      }
    }
  }
}
