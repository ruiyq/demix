import DemixCore
import Foundation

enum SeparationModelChoice: String, CaseIterable, Identifiable {
  case uvr
  case spleeter
  case htdemucs

  var id: String { rawValue }

  var title: String {
    switch self {
    case .uvr: return "UVR MDX-Net 3"
    case .spleeter: return "Spleeter fp16"
    case .htdemucs: return "HTDemucs"
    }
  }

  var shortTitle: String {
    switch self {
    case .uvr: return "UVR"
    case .spleeter: return "Spleeter"
    case .htdemucs: return "HTDemucs"
    }
  }

  var subtitle: String {
    switch self {
    case .uvr: return "28 MB · 直连 ORT + CoreML EP · 默认"
    case .spleeter: return "34 MB · 更快 · 兜底"
    case .htdemucs: return "233 MB · 4 stem · 10 s 窗口 · 首窗后播放"
    }
  }

  var sherpaModel: SherpaModel? {
    let bundle = Bundle.main
    switch self {
    case .uvr:
      guard
        let url = bundle.url(
          forResource: "UVR_MDXNET_3_9662",
          withExtension: "onnx",
          subdirectory: "Models"
        )
      else { return nil }
      return .uvr(path: url.path)
    case .spleeter:
      guard
        let vocals = bundle.url(
          forResource: "vocals.fp16",
          withExtension: "onnx",
          subdirectory: "Models/spleeter"
        ),
        let accompaniment = bundle.url(
          forResource: "accompaniment.fp16",
          withExtension: "onnx",
          subdirectory: "Models/spleeter"
        )
      else { return nil }
      return .spleeter(vocals: vocals.path, accompaniment: accompaniment.path)
    case .htdemucs:
      return nil
    }
  }

  var uvrModelURL: URL? {
    guard let root = Bundle.main.resourceURL else { return nil }
    let url = root.appendingPathComponent("Models/UVR_MDXNET_3_9662.onnx")
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  var htdemucsModelURL: URL? {
    guard let root = Bundle.main.resourceURL else { return nil }
    let url = root.appendingPathComponent(
      "Models/htdemucs/HTDemucs_CoreML_FP16.mlpackage",
      isDirectory: true
    )
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  var isAvailable: Bool {
    switch self {
    case .uvr:
      return uvrModelURL != nil
    case .spleeter:
      return sherpaModel != nil
    case .htdemucs:
      guard #available(iOS 17.0, macOS 14.0, *) else { return false }
      return htdemucsModelURL != nil
    }
  }

  static var available: [SeparationModelChoice] {
    allCases.filter(\.isAvailable)
  }
}
