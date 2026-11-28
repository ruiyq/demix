import Foundation
import SherpaOnnx

public enum SherpaModel: Equatable {
  case uvr(path: String)
  case spleeter(vocals: String, accompaniment: String)

  public var displayName: String {
    switch self {
    case .uvr:
      return "UVR MDX-Net 3 (28 MB)"
    case .spleeter:
      return "Spleeter 2stems fp16 (34 MB)"
    }
  }
}

/// Wraps sherpa-onnx's offline source separator. sherpa-onnx computes the
/// STFT/iSTFT internally and returns [vocals, accompaniment] at 44.1 kHz.
public final class SherpaBackend: SeparationBackend {
  public let displayName: String
  public let providerDescription: String
  private let separator: SourceSeparator
  private let inputSampleRate: Int

  public init(
    model: SherpaModel,
    numThreads: Int = 4,
    preferredProvider: String = "cpu",
    debug: Bool = false
  ) throws {
    displayName = model.displayName
    let modelPath: String
    switch model {
    case .uvr(let path):
      modelPath = path
    case .spleeter(let vocals, let accompaniment):
      modelPath = vocals + " | " + accompaniment
    }

    let candidates = preferredProvider == "cpu" ? ["cpu"] : [preferredProvider, "cpu"]
    var lastError: String?

    for provider in candidates {
      var config = SourceSeparationConfig()
      config.numThreads = max(1, numThreads)
      config.debug = debug
      config.provider = provider

      switch model {
      case .uvr(let path):
        guard FileManager.default.fileExists(atPath: path) else {
          throw SeparationError.modelMissing(path)
        }
        config.uvr = .init(model: path)
      case .spleeter(let vocals, let accompaniment):
        guard FileManager.default.fileExists(atPath: vocals),
          FileManager.default.fileExists(atPath: accompaniment)
        else {
          throw SeparationError.modelMissing(vocals + " | " + accompaniment)
        }
        config.spleeter = .init(vocals: vocals, accompaniment: accompaniment)
      }

      if let separator = SourceSeparator(config: config) {
        self.separator = separator
        self.inputSampleRate = 44_100
        self.providerDescription = provider
        if debug {
          print("[SherpaBackend] using provider=\(provider) model=\(modelPath)")
        }
        return
      }

      lastError = "provider=\(provider)（\(model.displayName)）"
    }

    throw SeparationError.engineInitializationFailed(lastError ?? "unknown")
  }

  public func separate(_ input: StereoBuffer) throws
    -> (vocals: StereoBuffer, accompaniment: StereoBuffer)
  {
    guard input.sampleRate == inputSampleRate else {
      throw SeparationError.unsupportedSampleRate(input.sampleRate)
    }

    let flat = input.left + input.right
    let audio = AudioData(
      samples: flat,
      channelCount: 2,
      sampleRate: input.sampleRate
    )

    guard let stems = separator.process(buffer: audio) else {
      throw SeparationError.inferenceFailed
    }
    guard stems.count >= 2 else {
      throw SeparationError.unexpectedStemCount(stems.count)
    }

    let vocals = stereoBuffer(from: stems[0], frameCount: input.frameCount)
    let accompaniment = stereoBuffer(from: stems[1], frameCount: input.frameCount)
    return (vocals, accompaniment)
  }

  private func stereoBuffer(from data: AudioData, frameCount: Int) -> StereoBuffer {
    var left = [Float](repeating: 0, count: frameCount)
    var right = [Float](repeating: 0, count: frameCount)

    data.withUnsafeBufferPointer { source in
      guard let base = source.baseAddress else { return }
      let available = min(frameCount, data.samplesPerChannel)
      guard available > 0 else { return }

      left.withUnsafeMutableBufferPointer { dst in
        dst.baseAddress?.update(from: base, count: available)
      }

      if data.channelCount > 1 {
        right.withUnsafeMutableBufferPointer { dst in
          dst.baseAddress?.update(from: base + data.samplesPerChannel, count: available)
        }
      } else {
        right = left
      }
    }

    return StereoBuffer(left: left, right: right, sampleRate: data.sampleRate)
  }
}
