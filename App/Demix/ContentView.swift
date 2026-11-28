import DemixCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
  @StateObject private var model = PlayerModel()
  @State private var isImporterPresented = false
  @State private var autoplayPending = false

  var body: some View {
    ZStack {
      background

      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          header
          if model.modelMissing {
            modelMissingBanner
          }
          songCard
          transportCard
          statsCard
          footnote
        }
        .padding(20)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
      }
    }
    .fileImporter(
      isPresented: $isImporterPresented,
      allowedContentTypes: [.audio],
      allowsMultipleSelection: false
    ) { result in
      switch result {
      case .success(let urls):
        if let url = urls.first { model.load(url: url) }
      case .failure(let error):
        model.lastError = error.localizedDescription
      }
    }
    .alert(
      "出错了",
      isPresented: Binding(
        get: { model.lastError != nil },
        set: { if !$0 { model.lastError = nil } }
      )
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(model.lastError ?? "")
    }
    .onAppear(perform: loadAutomationFileIfNeeded)
    .onChange(of: model.isReady) { ready in
      guard ready, autoplayPending else { return }
      autoplayPending = false
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
        model.togglePlay()
      }
    }
  }

  /// Dev hook used by the macOS verification target and by on-device runs:
  ///   DEMIX_AUTOLOAD=/path/song.wav DEMIX_AUTOPLAY=1
  /// On iOS the sandbox path is unknown from the host, so also accept a file
  /// name resolved inside the app's Documents directory:
  ///   DEMIX_AUTOLOAD_NAME=qi-feng-le-zh.wav DEMIX_AUTOPLAY=1
  private func loadAutomationFileIfNeeded() {
    let environment = ProcessInfo.processInfo.environment
    var url: URL?
    if let path = environment["DEMIX_AUTOLOAD"],
      FileManager.default.fileExists(atPath: path)
    {
      url = URL(fileURLWithPath: path)
    } else if let name = environment["DEMIX_AUTOLOAD_NAME"],
      let documents = FileManager.default.urls(
        for: .documentDirectory, in: .userDomainMask
      ).first
    {
      let candidate = documents.appendingPathComponent(name)
      if FileManager.default.fileExists(atPath: candidate.path) {
        url = candidate
      }
    }
    guard let url else { return }
    autoplayPending = environment["DEMIX_AUTOPLAY"] == "1"
    model.load(url: url)
  }

  private var background: some View {
    LinearGradient(
      colors: [
        Color(red: 0.06, green: 0.08, blue: 0.13),
        Color(red: 0.10, green: 0.07, blue: 0.16),
      ],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
    .ignoresSafeArea()
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Demix")
        .font(.system(size: 36, weight: .bold, design: .rounded))
        .foregroundStyle(.white)
      Text("端侧歌曲人声 / 伴奏分离")
        .font(.subheadline)
        .foregroundStyle(.white.opacity(0.65))
    }
    .padding(.top, 12)
  }

  private var modelMissingBanner: some View {
    card {
      VStack(alignment: .leading, spacing: 8) {
        Label("模型未下载", systemImage: "exclamationmark.triangle.fill")
          .font(.headline)
          .foregroundStyle(.orange)
        Text("在仓库根目录运行：")
          .font(.footnote)
          .foregroundStyle(.white.opacity(0.7))
        Text(model.missingModelHint)
          .font(.system(.footnote, design: .monospaced))
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        Text("然后把模型加入 App/Resources/Models/ 并重新运行 Build。")
          .font(.footnote)
          .foregroundStyle(.white.opacity(0.7))
      }
    }
  }

  private var songCard: some View {
    card {
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .firstTextBaseline) {
          VStack(alignment: .leading, spacing: 4) {
            Text(model.fileName ?? "还没有选择歌曲")
              .font(.headline)
              .foregroundStyle(.white)
              .lineLimit(1)
            Text(model.fileName == nil ? "支持 wav / mp3 / m4a 等" : timeText(model.duration))
              .font(.footnote)
              .foregroundStyle(.white.opacity(0.55))
          }
          Spacer()
          Button {
            isImporterPresented = true
          } label: {
            Label("选择歌曲", systemImage: "folder")
              .font(.subheadline.weight(.semibold))
          }
          .buttonStyle(.borderedProminent)
          .tint(.purple)
          .disabled(model.isPreparing)
        }

        if model.isPreparing {
          ProgressView()
            .tint(.white)
        }
      }
    }
  }

  private var transportCard: some View {
    card {
      VStack(alignment: .leading, spacing: 16) {
        ProgressView(value: model.progress)
          .tint(.purple)

        HStack(spacing: 18) {
          Button {
            model.togglePlay()
          } label: {
            Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
              .font(.system(size: 22, weight: .bold))
              .frame(width: 58, height: 58)
              .background(Color.purple, in: Circle())
              .foregroundStyle(.white)
          }
          .buttonStyle(.plain)
          .disabled(!model.canPlay || model.isBuffering)

          Button {
            model.stop()
          } label: {
            Image(systemName: "stop.fill")
              .font(.system(size: 16, weight: .bold))
              .frame(width: 44, height: 44)
              .background(Color.white.opacity(0.12), in: Circle())
              .foregroundStyle(.white.opacity(0.85))
          }
          .buttonStyle(.plain)
          .disabled(model.fileName == nil)

          Spacer()

          Picker(
            "输出",
            selection: Binding(
              get: { model.selectedStem },
              set: { model.selectStem($0) }
            )
          ) {
            Text("原声").tag(PlayerModel.OutputStem.original)
            Text("人声").tag(PlayerModel.OutputStem.vocals)
            Text("伴奏").tag(PlayerModel.OutputStem.accompaniment)
          }
          .pickerStyle(.segmented)
          .frame(maxWidth: 240)
        }

        HStack {
          statusDot
          Text(statusText)
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.7))
          Spacer()
          Text(String(format: "%.1f / %.1f s", model.progress * model.duration, model.duration))
            .font(.system(.footnote, design: .monospaced))
            .foregroundStyle(.white.opacity(0.5))
        }

        Divider().overlay(Color.white.opacity(0.1))

        HStack {
          Toggle("整首预渲染", isOn: $model.preRender)
            .toggleStyle(.switch)
            .tint(.purple)
            .font(.footnote)
          Spacer()
          Text(
            model.isHTDemucs
              ? (model.preRender ? "整首处理完再播放" : "首窗后开始播放（边分离边播放）")
              : (model.preRender ? "先分离完再播放，最稳" : "边分离边播放")
          )
          .font(.caption2)
          .foregroundStyle(.white.opacity(0.45))
        }

        HStack {
          Toggle(
            "麦克风混音（卡拉 OK）",
            isOn: Binding(
              get: { model.karaokeEnabled },
              set: { model.setKaraoke($0) }
            )
          )
          .toggleStyle(.switch)
          .tint(.purple)
          .font(.footnote)
          Spacer()
          Text(karaokeHint)
            .font(.caption2)
            .foregroundStyle(
              model.karaokeUsesSpeaker || model.karaokeUsesBluetooth
                ? Color.orange : .white.opacity(0.45)
            )
        }

        if model.karaokeEnabled {
          HStack(spacing: 8) {
            Image(systemName: "mic.fill")
              .font(.caption2)
              .foregroundStyle(.white.opacity(0.6))
            GeometryReader { proxy in
              ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                  .fill(Color.purple)
                  .frame(width: max(2, proxy.size.width * CGFloat(model.micLevel)))
              }
            }
            .frame(height: 4)
          }
          .transition(.opacity)
        }

        VStack(alignment: .leading, spacing: 10) {
          volumeRow(
            "模型·\(model.outputVolumeTitle)",
            icon: model.outputVolumeIcon,
            value: $model.outputVolume
          )
          volumeRow("麦克风", icon: "mic.fill", value: $model.micVolume)
          if !model.karaokeEnabled {
            Text("麦克风音量在开启卡拉 OK 后生效")
              .font(.caption2)
              .foregroundStyle(.white.opacity(0.35))
          }
          if model.karaokeEnabled {
            Text(model.karaokeLatencyText)
              .font(.system(.caption2, design: .monospaced))
              .foregroundStyle(
                model.karaokeUsesBluetooth ? Color.orange : .white.opacity(0.4)
              )
          }
        }

        if model.karaokeEnabled && model.karaokeUsesBluetooth {
          Text("蓝牙 A2DP 输出本身有 100–300 ms 延迟，麦克风监听会明显滞后；建议有线耳机或 LE Audio。")
            .font(.caption2)
            .foregroundStyle(.orange.opacity(0.9))
        }

        if model.karaokeEnabled && model.karaokeUsesSpeaker {
          Text("外放时麦克风会拾取伴奏，产生啸叫与浑浊；当前未启用回声消除，请插耳机。")
            .font(.caption2)
            .foregroundStyle(.orange.opacity(0.9))
        }

        VStack(alignment: .leading, spacing: 6) {
          Text("模型")
            .font(.caption)
            .foregroundStyle(.white.opacity(0.45))
          Picker(
            "模型",
            selection: Binding(
              get: { model.selectedModel },
              set: { model.selectModel($0) }
            )
          ) {
            ForEach(SeparationModelChoice.allCases) { choice in
              Text(choice.shortTitle).tag(choice)
            }
          }
          .pickerStyle(.segmented)
          .disabled(model.isPlaying || model.isBuffering)
          Text(model.selectedModel.subtitle)
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.4))
        }

        VStack(alignment: .leading, spacing: 6) {
          Text("分块窗口")
            .font(.caption)
            .foregroundStyle(.white.opacity(0.45))
          if let fixed = model.fixedWindowText {
            Text(fixed)
              .font(.system(.footnote, design: .monospaced))
              .foregroundStyle(.white.opacity(0.7))
          } else {
            Picker("分块窗口", selection: $model.chunkWindow) {
              ForEach(PlayerModel.ChunkWindow.allCases) { window in
                Text(window.title).tag(window)
              }
            }
            .pickerStyle(.segmented)
            .disabled(model.isPlaying || model.isBuffering)
            Text("\(model.chunkWindow.detail) · 算法窗口 \(model.algorithmWindowText)")
              .font(.caption2)
              .foregroundStyle(.white.opacity(0.4))
          }
        }
      }
    }
  }

  private var statsCard: some View {
    card {
      VStack(alignment: .leading, spacing: 12) {
        Text("运行状态")
          .font(.headline)
          .foregroundStyle(.white)

        statRow("推理后端", model.providerInfo)
        statRow("算法窗口", model.algorithmWindowText)
        statRow("缓冲 ahead", model.bufferedAheadText)
        statRow("推理速度", speedText)
        statRow("单窗推理", inferenceText)
        statRow("处理进度", String(format: "%.0f%%", model.stats.progress * 100))
      }
    }
  }

  private var footnote: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("UVR 现在直连 ONNX Runtime + CoreML EP：26.1 s 歌曲约 0.56 s（M1 Pro，≈46× 实时），首窗后即可播放。")
      Text("若动态 RTF ≥ 1，播放会进入缓冲：可切到 Spleeter，或打开「整首预渲染」。")
      Text("HTDemucs 10 s 窗口：首窗分离完即开始播放；若 RTF ≥ 1，可打开「整首预渲染」兜底。")
      Text("预构建的 sherpa-onnx 未启用 CoreML EP，当前是 CPU 多线程推理。")
    }
    .font(.caption2)
    .foregroundStyle(.white.opacity(0.35))
    .padding(.bottom, 24)
  }

  private func volumeRow(
    _ title: String,
    icon: String,
    value: Binding<Float>
  ) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon)
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.6))
        .frame(width: 14)
      Text(title)
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.7))
        .frame(width: 68, alignment: .leading)
      Slider(value: value, in: 0...1)
        .tint(.purple)
      Text("\(Int((value.wrappedValue * 100).rounded()))%")
        .font(.system(.caption2, design: .monospaced))
        .foregroundStyle(.white.opacity(0.5))
        .frame(width: 38, alignment: .trailing)
    }
  }

  private var karaokeHint: String {
    if !model.karaokeEnabled { return "伴奏 + 人声" }
    if model.karaokeUsesBluetooth { return "蓝牙输出：延迟较高" }
    return model.karaokeUsesSpeaker ? "外放：有啸叫风险" : "耳机：无需 AEC"
  }

  private var statusDot: some View {
    Circle()
      .fill(statusColor)
      .frame(width: 7, height: 7)
  }

  private var statusColor: Color {
    if model.isPreparing || model.isBuffering { return .orange }
    if model.isPlaying { return .green }
    if model.progress >= 0.999 && model.fileName != nil { return .gray }
    return .white.opacity(0.4)
  }

  private var statusText: String {
    if model.isPreparing { return "准备中…" }
    if model.isBuffering && model.isHTDemucs { return "HTDemucs 首窗处理中…" }
    if model.isBuffering { return "缓冲中…" }
    if model.isPlaying { return "播放中" }
    if model.fileName == nil { return "等待选择歌曲" }
    if model.progress >= 0.999 { return "已结束" }
    return model.isReady ? "就绪" : "等待模型"
  }

  private var speedText: String {
    let rtf = model.stats.realTimeFactor
    guard rtf > 0 else { return "—" }
    return String(format: "RTF %.2f · %.1f× 实时", rtf, 1 / rtf)
  }

  private var inferenceText: String {
    let seconds = model.stats.lastInferenceSeconds
    guard seconds > 0 else { return "—" }
    return String(format: "%.0f ms", seconds * 1000)
  }

  private func timeText(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "" }
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
  }

  private func statRow(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(label)
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.5))
      Spacer()
      Text(value)
        .font(.system(.footnote, design: .monospaced))
        .foregroundStyle(.white.opacity(0.85))
        .multilineTextAlignment(.trailing)
    }
  }

  private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    content()
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .fill(Color.white.opacity(0.055))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 22, style: .continuous)
          .stroke(Color.white.opacity(0.08), lineWidth: 1)
      )
  }
}

#Preview {
  ContentView()
}
