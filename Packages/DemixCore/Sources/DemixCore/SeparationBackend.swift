import Foundation

public enum SeparationError: LocalizedError {
  case modelMissing(String)
  case unsupportedSampleRate(Int)
  case engineInitializationFailed(String)
  case inferenceFailed
  case unexpectedStemCount(Int)
  case audioLoadFailed(String)
  case audioWriteFailed(String)

  public var errorDescription: String? {
    switch self {
    case .modelMissing(let path):
      return "模型文件不存在：\(path)\n请先运行 scripts/download_models.sh"
    case .unsupportedSampleRate(let rate):
      return "不支持的采样率：\(rate) Hz（需要 44100 Hz）"
    case .engineInitializationFailed(let detail):
      return "分离引擎初始化失败：\(detail)"
    case .inferenceFailed:
      return "分离推理失败"
    case .unexpectedStemCount(let count):
      return "模型返回的 stem 数量异常：\(count)"
    case .audioLoadFailed(let detail):
      return "音频读取失败：\(detail)"
    case .audioWriteFailed(let detail):
      return "音频写入失败：\(detail)"
    }
  }
}

/// Synchronous separation backend. Calls are serialized by the caller.
public protocol SeparationBackend: AnyObject {
  var displayName: String { get }
  var providerDescription: String { get }

  /// Fixed model window, if the backend has one. `nil` means the app's
  /// configurable streaming window should be used.
  var preferredChunkFrames: Int? { get }
  var preferredOverlapFrames: Int? { get }

  /// Whether the caller may start playback after the first chunk and keep
  /// producing while audio plays. Fixed-window backends still need one full
  /// window of lookahead, but can stream after that.
  var supportsStreaming: Bool { get }

  /// How many emitted steps to buffer before starting playback. Streaming
  /// backends usually use 2; a fast fixed-window backend can start after the
  /// first step.
  var preferredPrebufferSteps: Double { get }

  func separate(_ input: StereoBuffer) throws -> (vocals: StereoBuffer, accompaniment: StereoBuffer)
}

public extension SeparationBackend {
  var preferredChunkFrames: Int? { nil }
  var preferredOverlapFrames: Int? { nil }
  var supportsStreaming: Bool { true }
  var preferredPrebufferSteps: Double { 2 }
}
