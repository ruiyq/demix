import Foundation

/// Planar stereo audio. Channel layout matches sherpa-onnx's `AudioData`:
/// `[L0, L1, ..., R0, R1, ...]`.
public struct StereoBuffer: Sendable, Equatable {
  public let left: [Float]
  public let right: [Float]
  public let sampleRate: Int

  public var frameCount: Int { left.count }
  public var duration: Double { Double(frameCount) / Double(sampleRate) }

  public init(left: [Float], right: [Float], sampleRate: Int) {
    precondition(left.count == right.count, "Stereo channels must have equal length")
    self.left = left
    self.right = right
    self.sampleRate = sampleRate
  }

  public init(interleaved: [Float], sampleRate: Int) {
    let frames = interleaved.count / 2
    var l = [Float](repeating: 0, count: frames)
    var r = [Float](repeating: 0, count: frames)
    for i in 0..<frames {
      l[i] = interleaved[2 * i]
      r[i] = interleaved[2 * i + 1]
    }
    self.init(left: l, right: r, sampleRate: sampleRate)
  }

  public static func silence(frames: Int, sampleRate: Int) -> StereoBuffer {
    StereoBuffer(
      left: [Float](repeating: 0, count: frames),
      right: [Float](repeating: 0, count: frames),
      sampleRate: sampleRate
    )
  }

  public func slice(_ range: Range<Int>) -> StereoBuffer {
    let lower = min(max(0, range.lowerBound), frameCount)
    let upper = min(max(lower, range.upperBound), frameCount)
    return StereoBuffer(
      left: Array(left[lower..<upper]),
      right: Array(right[lower..<upper]),
      sampleRate: sampleRate
    )
  }

  /// Pads with silence or trims to exactly `frames`.
  public func fitted(to frames: Int) -> StereoBuffer {
    guard frames >= 0 else { return StereoBuffer.silence(frames: 0, sampleRate: sampleRate) }
    if frames == frameCount { return self }
    if frames < frameCount { return slice(0..<frames) }
    return padded(to: frames)
  }

  public func padded(to frames: Int) -> StereoBuffer {
    guard frames > frameCount else { return fitted(to: frames) }
    let zeros = frames - frameCount
    return StereoBuffer(
      left: left + [Float](repeating: 0, count: zeros),
      right: right + [Float](repeating: 0, count: zeros),
      sampleRate: sampleRate
    )
  }

  public func appended(_ other: StereoBuffer) -> StereoBuffer {
    precondition(sampleRate == other.sampleRate, "Sample rates differ")
    return StereoBuffer(
      left: left + other.left,
      right: right + other.right,
      sampleRate: sampleRate
    )
  }

  public func scaled(by gain: Float) -> StereoBuffer {
    guard gain != 1 else { return self }
    return StereoBuffer(
      left: left.map { $0 * gain },
      right: right.map { $0 * gain },
      sampleRate: sampleRate
    )
  }

  /// Linear fade-in over the first `seconds`. Used to remove STFT edge clicks.
  public func fadeIn(seconds: Double = 0.05) -> StereoBuffer {
    let frames = min(Int(seconds * Double(sampleRate)), frameCount / 2)
    guard frames > 0 else { return self }
    var left = self.left
    var right = self.right
    for i in 0..<frames {
      let gain = Float(i) / Float(frames)
      left[i] *= gain
      right[i] *= gain
    }
    return StereoBuffer(left: left, right: right, sampleRate: sampleRate)
  }

  /// Linear fade-out over the last `seconds`.
  public func fadeOut(seconds: Double = 0.05) -> StereoBuffer {
    let frames = min(Int(seconds * Double(sampleRate)), frameCount / 2)
    guard frames > 0 else { return self }
    var left = self.left
    var right = self.right
    for i in 0..<frames {
      let gain = Float(frames - i) / Float(frames)
      let index = frameCount - 1 - i
      left[index] *= gain
      right[index] *= gain
    }
    return StereoBuffer(left: left, right: right, sampleRate: sampleRate)
  }

  /// Mutes the outermost `seconds` and ramps back to unity over
  /// `rampSeconds`. Spleeter's iSTFT produces a very loud click inside the
  /// last ~20 ms of every window; a gradual fade is not steep enough to remove
  /// it, so the outer region is actually muted. Both edges sit under the next
  /// window's overlap, so nothing audible is lost.
  public func mutedEdges(seconds: Double = 0.03, rampSeconds: Double = 0.005) -> StereoBuffer {
    let mute = min(Int(seconds * Double(sampleRate)), frameCount / 2)
    guard mute > 0 else { return self }
    let ramp = min(max(1, Int(rampSeconds * Double(sampleRate))), frameCount / 2 - mute)
    var left = self.left
    var right = self.right

    func apply(_ index: Int, _ gain: Float) {
      left[index] *= gain
      right[index] *= gain
    }

    for i in 0..<mute {
      apply(i, 0)
      apply(frameCount - 1 - i, 0)
    }
    if ramp > 0 {
      for i in 0..<ramp {
        let gain = Float(i) / Float(ramp)
        apply(mute + i, gain)
        apply(frameCount - 1 - mute - i, gain)
      }
    }
    return StereoBuffer(left: left, right: right, sampleRate: sampleRate)
  }

  public var peak: Float {
    var maxValue: Float = 0
    for value in left where abs(value) > maxValue { maxValue = abs(value) }
    for value in right where abs(value) > maxValue { maxValue = abs(value) }
    return maxValue
  }
}

public enum StereoBufferAssembler {
  public static func concatenate(_ buffers: [StereoBuffer]) -> StereoBuffer {
    guard let first = buffers.first else {
      return StereoBuffer.silence(frames: 0, sampleRate: 44_100)
    }
    var left: [Float] = []
    var right: [Float] = []
    left.reserveCapacity(buffers.reduce(0) { $0 + $1.frameCount })
    right.reserveCapacity(left.capacity)
    for buffer in buffers where buffer.sampleRate == first.sampleRate {
      left.append(contentsOf: buffer.left)
      right.append(contentsOf: buffer.right)
    }
    return StereoBuffer(left: left, right: right, sampleRate: first.sampleRate)
  }
}
