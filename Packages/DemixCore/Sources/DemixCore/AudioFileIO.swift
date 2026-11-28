import AVFoundation
import Foundation

public enum AudioFileIO {
  public static let targetSampleRate: Double = 44_100

  /// Decodes and resamples to 44.1 kHz stereo Float32.
  public static func load(url: URL) throws -> StereoBuffer {
    let file: AVAudioFile
    do {
      file = try AVAudioFile(forReading: url)
    } catch {
      throw SeparationError.audioLoadFailed(error.localizedDescription)
    }

    guard file.length > 0 else {
      throw SeparationError.audioLoadFailed("文件为空")
    }

    let sourceFormat = file.processingFormat
    guard
      let sourceBuffer = AVAudioPCMBuffer(
        pcmFormat: sourceFormat,
        frameCapacity: AVAudioFrameCount(file.length)
      )
    else {
      throw SeparationError.audioLoadFailed("无法分配解码缓冲区")
    }

    do {
      try file.read(into: sourceBuffer)
    } catch {
      throw SeparationError.audioLoadFailed(error.localizedDescription)
    }

    guard sourceBuffer.frameLength > 0 else {
      throw SeparationError.audioLoadFailed("解码后没有音频帧")
    }

    let targetFormat = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: targetSampleRate,
      channels: 2,
      interleaved: false
    )!

    if formatsMatch(sourceFormat, targetFormat) {
      return stereoBuffer(from: sourceBuffer)
    }

    guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
      throw SeparationError.audioLoadFailed("无法创建音频转换器")
    }

    let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
    let capacity =
      AVAudioFrameCount((Double(sourceBuffer.frameLength) * ratio).rounded(.up)) + 4096
    guard
      let outputBuffer = AVAudioPCMBuffer(
        pcmFormat: targetFormat,
        frameCapacity: capacity
      )
    else {
      throw SeparationError.audioLoadFailed("无法分配重采样缓冲区")
    }

    var suppliedInput = false
    var conversionError: NSError?
    let status = converter.convert(to: outputBuffer, error: &conversionError) {
      _, outputStatus in
      if suppliedInput {
        outputStatus.pointee = .endOfStream
        return nil
      }
      suppliedInput = true
      outputStatus.pointee = .haveData
      return sourceBuffer
    }

    if let conversionError {
      throw SeparationError.audioLoadFailed(conversionError.localizedDescription)
    }
    switch status {
    case .error:
      throw SeparationError.audioLoadFailed("重采样失败")
    case .endOfStream, .haveData, .inputRanDry:
      break
    @unknown default:
      break
    }

    guard outputBuffer.frameLength > 0 else {
      throw SeparationError.audioLoadFailed("重采样后没有音频帧")
    }
    return stereoBuffer(from: outputBuffer)
  }

  public static func write(_ buffer: StereoBuffer, to url: URL) throws {
    // Audio files cannot store non-interleaved PCM; write interleaved float32.
    let format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: Double(buffer.sampleRate),
      channels: 2,
      interleaved: true
    )!

    let file: AVAudioFile
    do {
      file = try AVAudioFile(
        forWriting: url,
        settings: format.settings,
        commonFormat: .pcmFormatFloat32,
        interleaved: true
      )
    } catch {
      throw SeparationError.audioWriteFailed(error.localizedDescription)
    }

    guard
      let pcm = AVAudioPCMBuffer(
        pcmFormat: format,
        frameCapacity: AVAudioFrameCount(buffer.frameCount)
      ),
      let channels = pcm.floatChannelData
    else {
      throw SeparationError.audioWriteFailed("无法分配输出缓冲区")
    }

    pcm.frameLength = AVAudioFrameCount(buffer.frameCount)
    let interleaved = channels[0]
    for i in 0..<buffer.frameCount {
      interleaved[2 * i] = buffer.left[i]
      interleaved[2 * i + 1] = buffer.right[i]
    }

    do {
      try file.write(from: pcm)
    } catch {
      throw SeparationError.audioWriteFailed(error.localizedDescription)
    }
  }

  private static func formatsMatch(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
    a.sampleRate == b.sampleRate
      && a.channelCount == b.channelCount
      && a.commonFormat == b.commonFormat
      && a.isInterleaved == b.isInterleaved
  }

  private static func stereoBuffer(from buffer: AVAudioPCMBuffer) -> StereoBuffer {
    let frames = Int(buffer.frameLength)
    guard let channels = buffer.floatChannelData else {
      return StereoBuffer.silence(frames: frames, sampleRate: Int(buffer.format.sampleRate))
    }

    let left = Array(UnsafeBufferPointer(start: channels[0], count: frames))
    let right: [Float]
    if buffer.format.channelCount > 1 {
      right = Array(UnsafeBufferPointer(start: channels[1], count: frames))
    } else {
      right = left
    }
    return StereoBuffer(
      left: left,
      right: right,
      sampleRate: Int(buffer.format.sampleRate.rounded())
    )
  }
}
