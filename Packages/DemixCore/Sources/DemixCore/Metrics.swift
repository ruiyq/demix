import Foundation

public struct ProcessingStats: Sendable {
  public var chunkCount: Int = 0
  public var totalInferenceSeconds: Double = 0
  public var lastInferenceSeconds: Double = 0
  public var processedAudioSeconds: Double = 0
  public var progress: Double = 0

  public init() {}

  public var averageInferenceSeconds: Double {
    chunkCount > 0 ? totalInferenceSeconds / Double(chunkCount) : 0
  }

  /// Inference wall time divided by source audio duration. < 1 means the
  /// producer can stay ahead of playback.
  public var realTimeFactor: Double {
    processedAudioSeconds > 0 ? totalInferenceSeconds / processedAudioSeconds : 0
  }

  public var speedMultiple: Double {
    realTimeFactor > 0 ? 1 / realTimeFactor : 0
  }
}

public final class StatsRecorder {
  private let lock = NSLock()
  private var stats = ProcessingStats()

  public init() {}

  public func reset() {
    lock.lock()
    stats = ProcessingStats()
    lock.unlock()
  }

  public func record(chunk: SeparatedChunk, progress: Double) {
    lock.lock()
    stats.chunkCount += 1
    stats.totalInferenceSeconds += chunk.inferenceSeconds
    stats.lastInferenceSeconds = chunk.inferenceSeconds
    stats.processedAudioSeconds += chunk.duration
    stats.progress = progress
    lock.unlock()
  }

  public func snapshot() -> ProcessingStats {
    lock.lock()
    defer { lock.unlock() }
    return stats
  }
}
