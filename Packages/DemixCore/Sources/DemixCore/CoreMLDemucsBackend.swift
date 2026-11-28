import Accelerate
import CoreML
import Foundation

/// Offline HTDemucs backend using the standalone CoreML package from
/// https://huggingface.co/dexxdean/htdemucs-coreml
///
/// This package contains the full STFT/iSTFT + transformer graph:
///   input  "audio"   [1, 2, segmentFrames]  Float32
///   output "sources" [1, 4, 2, segmentFrames] (vocals, drums, bass, other)
///
/// It is deliberately offline-only. The app pre-renders the whole song with
/// `ChunkedSeparator`, then plays the vocals/accompaniment stems.
@available(iOS 17.0, macOS 14.0, *)
public final class CoreMLDemucsBackend: SeparationBackend {
  public let displayName = "HTDemucs (10 s)"
  public let providerDescription: String
  public let preferredChunkFrames: Int?
  public let preferredOverlapFrames: Int?
  /// One full 10 s window is the algorithmic lookahead; after the first
  /// 9 s step is emitted we can start playback and keep producing.
  public var supportsStreaming: Bool { true }
  public var preferredPrebufferSteps: Double { 1 }

  private let model: MLModel
  private let segmentFrames: Int
  private let inputName = "audio"
  private let outputName = "sources"

  public init(modelURL: URL, computeUnits: MLComputeUnits = .cpuAndGPU) throws {
    guard FileManager.default.fileExists(atPath: modelURL.path) else {
      throw SeparationError.modelMissing(modelURL.path)
    }

    let configuration = MLModelConfiguration()
    configuration.computeUnits = computeUnits

    do {
      self.model = try Self.loadModel(at: modelURL, configuration: configuration)
    } catch {
      throw SeparationError.engineInitializationFailed(
        "HTDemucs CoreML: \(error.localizedDescription)"
      )
    }

    let description = model.modelDescription
    guard
      let input = description.inputDescriptionsByName["audio"]?.multiArrayConstraint,
      let output = description.outputDescriptionsByName["sources"]?.multiArrayConstraint,
      input.shape.count == 3,
      output.shape.count == 4
    else {
      throw SeparationError.engineInitializationFailed(
        "HTDemucs CoreML: unexpected model inputs/outputs"
      )
    }

    let frames = input.shape[2].intValue
    guard frames > 0, output.shape[2].intValue == 2, output.shape[3].intValue == frames else {
      throw SeparationError.engineInitializationFailed(
        "HTDemucs CoreML: unsupported segment shape"
      )
    }

    self.segmentFrames = frames
    self.preferredChunkFrames = frames
    self.preferredOverlapFrames = max(1, min(44_100, frames / 4))

    switch computeUnits {
    case .cpuOnly: providerDescription = "CoreML · CPU-only"
    case .cpuAndGPU: providerDescription = "CoreML · CPU+GPU"
    case .cpuAndNeuralEngine: providerDescription = "CoreML · CPU+ANE"
    case .all: providerDescription = "CoreML · All"
    @unknown default: providerDescription = "CoreML"
    }

    // The first prediction on a freshly loaded CoreML graph is roughly 10x
    // slower (GPU/CoreML warm-up). Pay that during "loading model" so the
    // first real chunk — and therefore streaming start — is fast.
    let warmUp = StereoBuffer.silence(
      frames: segmentFrames,
      sampleRate: 44_100
    )
    _ = try? separate(warmUp)
  }

  public func separate(_ input: StereoBuffer) throws
    -> (vocals: StereoBuffer, accompaniment: StereoBuffer)
  {
    guard input.sampleRate == 44_100 else {
      throw SeparationError.unsupportedSampleRate(input.sampleRate)
    }

    let segment = input.fitted(to: segmentFrames)
    let audio = try makeAudioArray(segment)

    let provider: MLFeatureProvider
    do {
      provider = try MLDictionaryFeatureProvider(dictionary: [
        inputName: MLFeatureValue(multiArray: audio)
      ])
    } catch {
      throw SeparationError.inferenceFailed
    }

    let output: MLFeatureProvider
    do {
      output = try model.prediction(from: provider)
    } catch {
      throw SeparationError.engineInitializationFailed(
        "HTDemucs prediction: \(error.localizedDescription)"
      )
    }

    guard let sources = output.featureValue(for: outputName)?.multiArrayValue else {
      throw SeparationError.inferenceFailed
    }
    return try extractStems(from: sources)
  }

  // MARK: - Input

  private func makeAudioArray(_ buffer: StereoBuffer) throws -> MLMultiArray {
    let array = try MLMultiArray(
      shape: [1, 2, NSNumber(value: segmentFrames)],
      dataType: .float32
    )
    let strides = array.strides.map { $0.intValue }
    let pointer = array.dataPointer.bindMemory(to: Float.self, capacity: array.count)

    for channel in 0..<2 {
      let source = channel == 0 ? buffer.left : buffer.right
      let base = channel * strides[1]
      if strides[2] == 1 {
        source.withUnsafeBufferPointer { src in
          memcpy(
            pointer + base,
            src.baseAddress!,
            segmentFrames * MemoryLayout<Float>.size
          )
        }
      } else {
        for i in 0..<segmentFrames {
          pointer[base + i * strides[2]] = source[i]
        }
      }
    }
    return array
  }

  // MARK: - Output

  /// Model order is [vocals, drums, bass, other]. Vocals is emitted directly;
  /// drums + bass + other become the accompaniment.
  private func extractStems(from sources: MLMultiArray) throws
    -> (vocals: StereoBuffer, accompaniment: StereoBuffer)
  {
    let shape = sources.shape.map { $0.intValue }
    guard shape.count == 4, shape[1] == 4, shape[2] == 2, shape[3] == segmentFrames else {
      throw SeparationError.inferenceFailed
    }

    let strides = sources.strides.map { $0.intValue }
    let stemStride = strides[1]
    let channelStride = strides[2]
    let sampleStride = strides[3]

    var vocalsLeft = [Float](repeating: 0, count: segmentFrames)
    var vocalsRight = [Float](repeating: 0, count: segmentFrames)
    var accompanimentLeft = [Float](repeating: 0, count: segmentFrames)
    var accompanimentRight = [Float](repeating: 0, count: segmentFrames)

    if sources.dataType == .float16 {
      let pointer = sources.dataPointer.assumingMemoryBound(to: UInt16.self)
      for stem in 0..<4 {
        let left = readFloat16Row(
          pointer: pointer,
          base: stem * stemStride,
          stride: sampleStride,
          array: sources,
          stem: stem,
          channel: 0
        )
        let right = readFloat16Row(
          pointer: pointer,
          base: stem * stemStride + channelStride,
          stride: sampleStride,
          array: sources,
          stem: stem,
          channel: 1
        )
        if stem == 0 {
          vocalsLeft = left
          vocalsRight = right
        } else {
          for i in 0..<segmentFrames {
            accompanimentLeft[i] += left[i]
            accompanimentRight[i] += right[i]
          }
        }
      }
    } else if sources.dataType == .float32 {
      let pointer = sources.dataPointer.bindMemory(to: Float.self, capacity: sources.count)
      for stem in 0..<4 {
        let baseLeft = stem * stemStride
        let baseRight = baseLeft + channelStride
        for i in 0..<segmentFrames {
          let left = pointer[baseLeft + i * sampleStride]
          let right = pointer[baseRight + i * sampleStride]
          if stem == 0 {
            vocalsLeft[i] = left
            vocalsRight[i] = right
          } else {
            accompanimentLeft[i] += left
            accompanimentRight[i] += right
          }
        }
      }
    } else {
      throw SeparationError.inferenceFailed
    }

    return (
      StereoBuffer(left: vocalsLeft, right: vocalsRight, sampleRate: 44_100),
      StereoBuffer(
        left: accompanimentLeft,
        right: accompanimentRight,
        sampleRate: 44_100
      )
    )
  }

  /// Converts one FP16 output row without the `Float16(bitPattern:)`
  /// initializer, which trips Xcode 15's Release optimizer.
  private func readFloat16Row(
    pointer: UnsafePointer<UInt16>,
    base: Int,
    stride: Int,
    array: MLMultiArray,
    stem: Int,
    channel: Int
  ) -> [Float] {
    var row = [Float](repeating: 0, count: segmentFrames)
    if stride == 1 {
      var source = vImage_Buffer(
        data: UnsafeMutableRawPointer(mutating: pointer + base),
        height: 1,
        width: vImagePixelCount(segmentFrames),
        rowBytes: segmentFrames * MemoryLayout<UInt16>.size
      )
      row.withUnsafeMutableBufferPointer { destination in
        var target = vImage_Buffer(
          data: UnsafeMutableRawPointer(destination.baseAddress!),
          height: 1,
          width: vImagePixelCount(segmentFrames),
          rowBytes: segmentFrames * MemoryLayout<Float>.size
        )
        vImageConvert_Planar16FtoPlanarF(&source, &target, 0)
      }
    } else {
      for i in 0..<segmentFrames {
        row[i] = array[[0, stem, channel, i] as [NSNumber]].floatValue
      }
    }
    return row
  }

  // MARK: - Model loading

  private static func loadModel(
    at packageURL: URL,
    configuration: MLModelConfiguration
  ) throws -> MLModel {
    let fileManager = FileManager.default
    let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
    let directory = caches.appendingPathComponent("Demix", isDirectory: true)
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    let cachedURL = directory.appendingPathComponent(
      "HTDemucs_CoreML_FP16.mlmodelc",
      isDirectory: true
    )

    if fileManager.fileExists(atPath: cachedURL.path),
      let cached = try? MLModel(contentsOf: cachedURL, configuration: configuration)
    {
      return cached
    }

    let compiledURL = try MLModel.compileModel(at: packageURL)
    try? fileManager.removeItem(at: cachedURL)
    try fileManager.copyItem(at: compiledURL, to: cachedURL)
    return try MLModel(contentsOf: cachedURL, configuration: configuration)
  }
}
