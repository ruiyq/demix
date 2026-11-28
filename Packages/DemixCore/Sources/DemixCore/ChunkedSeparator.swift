import Foundation

public struct SeparatedChunk: Sendable {
  /// Absolute frame index of `vocals`/`accompaniment` in the source song.
  public let startFrame: Int
  public let vocals: StereoBuffer
  public let accompaniment: StereoBuffer
  public let inferenceSeconds: Double

  public var duration: Double { vocals.duration }
}

/// Turns a whole song into a sequence of overlapping windows, then crossfades
/// the overlapping regions back together.
///
/// With the UVR MDX-Net defaults (chunk 261120, overlap 65280) the model sees
/// 5.92 s of audio and emits 4.44 s of new material per call. Playback can start
/// after the first window, which is the "pre-decode, then separate ahead"
/// behaviour this demo is built around.
public final class ChunkedSeparator {
  public static let defaultChunkFrames = 261_120  // dim_t(256) * hop(1024)
  public static let defaultOverlapFrames = 65_280  // 25%

  public let chunkFrames: Int
  public let overlapFrames: Int
  public let stepFrames: Int
  private let backend: SeparationBackend

  public var chunkSeconds: Double { Double(chunkFrames) / 44_100 }
  public var stepSeconds: Double { Double(stepFrames) / 44_100 }

  public init(
    backend: SeparationBackend,
    chunkFrames: Int = ChunkedSeparator.defaultChunkFrames,
    overlapFrames: Int = ChunkedSeparator.defaultOverlapFrames
  ) {
    precondition(chunkFrames > 0)
    precondition(overlapFrames >= 0 && overlapFrames < chunkFrames)
    self.backend = backend
    self.chunkFrames = chunkFrames
    self.overlapFrames = overlapFrames
    self.stepFrames = chunkFrames - overlapFrames
  }

  /// Synchronous producer. `onChunk` is called on the caller's thread.
  public func run(
    source: StereoBuffer,
    shouldCancel: () -> Bool = { false },
    onChunk: (SeparatedChunk) -> Void,
    onProgress: (Double) -> Void = { _ in }
  ) throws {
    let totalFrames = source.frameCount
    guard totalFrames > 0 else { return }

    var start = 0
    var previousTailVocals: StereoBuffer?
    var previousTailAccompaniment: StereoBuffer?

    while start < totalFrames {
      if shouldCancel() { return }

      let remaining = totalFrames - start
      let validFrames = min(chunkFrames, remaining)
      let window = source.slice(start..<(start + validFrames)).padded(to: chunkFrames)

      let begin = CFAbsoluteTimeGetCurrent()
      let (vocals, accompaniment) = try backend.separate(window)
      let elapsed = CFAbsoluteTimeGetCurrent() - begin

      // Spleeter's iSTFT leaves a click at both ends of each model window.
      // Both edges sit inside the overlap region, so fading them is inaudible
      // once the neighbouring window is crossfaded in.
      let vocalChunk = vocals.fitted(to: chunkFrames).mutedEdges()
      let accompanimentChunk = accompaniment.fitted(to: chunkFrames).mutedEdges()

      let outputVocals: StereoBuffer
      let outputAccompaniment: StereoBuffer

      if let previousVocals = previousTailVocals,
        let previousAccompaniment = previousTailAccompaniment
      {
        let vocalHead = crossfade(
          previousVocals,
          vocalChunk.slice(0..<overlapFrames),
          frames: overlapFrames
        )
        let accompanimentHead = crossfade(
          previousAccompaniment,
          accompanimentChunk.slice(0..<overlapFrames),
          frames: overlapFrames
        )
        outputVocals = vocalHead.appended(vocalChunk.slice(overlapFrames..<stepFrames))
        outputAccompaniment =
          accompanimentHead.appended(accompanimentChunk.slice(overlapFrames..<stepFrames))
      } else {
        outputVocals = vocalChunk.slice(0..<stepFrames)
        outputAccompaniment = accompanimentChunk.slice(0..<stepFrames)
      }

      previousTailVocals = vocalChunk.slice(stepFrames..<chunkFrames)
      previousTailAccompaniment = accompanimentChunk.slice(stepFrames..<chunkFrames)

      let emittedFrames = min(stepFrames, remaining)
      var emittedVocals = outputVocals.fitted(to: emittedFrames)
      var emittedAccompaniment = outputAccompaniment.fitted(to: emittedFrames)

      // The final window is padded with silence, so its own fade-out lands
      // beyond the real audio. Fade the true song end explicitly.
      if start + stepFrames >= totalFrames {
        emittedVocals = emittedVocals.fadeOut()
        emittedAccompaniment = emittedAccompaniment.fadeOut()
      }

      onChunk(
        SeparatedChunk(
          startFrame: start,
          vocals: emittedVocals,
          accompaniment: emittedAccompaniment,
          inferenceSeconds: elapsed
        )
      )

      start += stepFrames
      onProgress(min(1.0, Double(start) / Double(totalFrames)))
    }
  }

  private func crossfade(
    _ from: StereoBuffer,
    _ to: StereoBuffer,
    frames: Int
  ) -> StereoBuffer {
    let n = max(0, min(frames, min(from.frameCount, to.frameCount)))
    guard n > 0 else {
      return StereoBuffer.silence(frames: 0, sampleRate: from.sampleRate)
    }

    var left = [Float](repeating: 0, count: n)
    var right = [Float](repeating: 0, count: n)
    let denominator = Float(max(1, n - 1))

    for i in 0..<n {
      let t = Float(i) / denominator
      let a = 1 - t
      left[i] = from.left[i] * a + to.left[i] * t
      right[i] = from.right[i] * a + to.right[i] * t
    }

    return StereoBuffer(left: left, right: right, sampleRate: from.sampleRate)
  }
}
