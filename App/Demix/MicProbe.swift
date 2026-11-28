import AVFoundation
import Foundation

/// Standalone microphone probe used to isolate AVAudioEngine input problems
/// from the app's graph. Enabled with `DEMIX_MIC_TEST=1`.
enum MicProbe {
  private static let path = "/tmp/demix-probe.log"
  private static var ticks = 0
  private static var engine: AVAudioEngine?

  static func run() {
    let engine = AVAudioEngine()
    Self.engine = engine
    let input = engine.inputNode
    var format = input.outputFormat(forBus: 0)
    if format.channelCount == 0 || format.sampleRate == 0 {
      format = input.inputFormat(forBus: 0)
    }
    log("probe format \(format.channelCount)ch \(format.sampleRate)Hz")

    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      guard let channels = buffer.floatChannelData else {
        log("probe buffer without float data")
        return
      }
      let frames = Int(buffer.frameLength)
      guard frames > 0 else { return }
      var sum: Float = 0
      for frame in 0..<frames {
        let value = channels[0][frame]
        sum += value * value
      }
      let rms = sqrtf(sum / Float(frames))
      ticks += 1
      if ticks % 24 == 0 {
        log(String(format: "probe rms=%.5f", rms))
      }
    }

    do {
      try engine.start()
      log("probe started running=\(engine.isRunning)")
    } catch {
      log("probe start error: \(error.localizedDescription)")
    }
  }

  private static func log(_ message: String) {
    guard let data = (message + "\n").data(using: .utf8) else { return }
    if let handle = FileHandle(forWritingAtPath: path) {
      handle.seekToEndOfFile()
      handle.write(data)
      try? handle.close()
    } else {
      try? data.write(to: URL(fileURLWithPath: path))
    }
  }
}
