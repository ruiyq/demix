import CMDX
import Foundation

/// UVR MDX-Net 3 through a direct ONNX Runtime session (no sherpa wrapper).
///
/// One 5.92 s window becomes exactly one [1,4,2048,256] model call. CoreML EP
/// is used by default and falls back to the CPU provider if session creation
/// fails; `DEMIX_MDX_CPU=1` forces CPU for A/B testing.
public final class MDXDirectBackend: SeparationBackend {
  public let displayName = "UVR MDX-Net 3 (direct ORT)"
  public private(set) var providerDescription: String
  public let preferredChunkFrames: Int?
  public let preferredOverlapFrames: Int?
  public var supportsStreaming: Bool { true }
  public var preferredPrebufferSteps: Double { 1 }

  private let session: OpaquePointer

  public init(modelURL: URL, useCoreML: Bool = true) throws {
    guard FileManager.default.fileExists(atPath: modelURL.path) else {
      throw SeparationError.modelMissing(modelURL.path)
    }

    let segment = Int(mdx_direct_segment_frames())
    var error = [CChar](repeating: 0, count: 512)
    let forceCPU = ProcessInfo.processInfo.environment["DEMIX_MDX_CPU"] == "1"
    let coreml = useCoreML && !forceCPU
    guard
      let created = mdx_direct_create(
        modelURL.path,
        coreml ? 1 : 0,
        &error,
        error.count
      )
    else {
      throw SeparationError.engineInitializationFailed(
        "MDX direct: \(Self.message(error))"
      )
    }

    self.session = created
    self.preferredChunkFrames = segment
    self.preferredOverlapFrames = segment / 4
    self.providerDescription = String(cString: mdx_direct_provider(created))

    print(
      "[MDXDirect] model=\(modelURL.lastPathComponent) segment=\(segment) "
        + "provider=\(providerDescription)")
  }

  deinit {
    mdx_direct_destroy(session)
  }

  public func separate(_ input: StereoBuffer) throws
    -> (vocals: StereoBuffer, accompaniment: StereoBuffer)
  {
    guard input.sampleRate == 44_100 else {
      throw SeparationError.unsupportedSampleRate(input.sampleRate)
    }
    guard let segment = preferredChunkFrames else {
      throw SeparationError.inferenceFailed
    }

    let source = input.fitted(to: segment)
    var vocalsLeft = [Float](repeating: 0, count: segment)
    var vocalsRight = [Float](repeating: 0, count: segment)
    var accompanimentLeft = [Float](repeating: 0, count: segment)
    var accompanimentRight = [Float](repeating: 0, count: segment)
    var error = [CChar](repeating: 0, count: 512)

    let status: Int32 = source.left.withUnsafeBufferPointer { left in
      source.right.withUnsafeBufferPointer { right in
        vocalsLeft.withUnsafeMutableBufferPointer { vl in
          vocalsRight.withUnsafeMutableBufferPointer { vr in
            accompanimentLeft.withUnsafeMutableBufferPointer { al in
              accompanimentRight.withUnsafeMutableBufferPointer { ar in
                mdx_direct_process(
                  session,
                  left.baseAddress,
                  right.baseAddress,
                  Int32(segment),
                  vl.baseAddress,
                  vr.baseAddress,
                  al.baseAddress,
                  ar.baseAddress,
                  &error,
                  error.count
                )
              }
            }
          }
        }
      }
    }

    guard status == 0 else {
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

  private static func message(_ buffer: [CChar]) -> String {
    let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
  }
}
