import AVFoundation
import DemixCore
import Foundation

// MARK: - Arguments

struct Options {
  var input = "Samples/qi-feng-le-zh.wav"
  var model = "uvr"
  var modelPath: String?
  var threads = 4
  var provider = "cpu"
  var chunked = false
  var both = false
  var chunkSeconds: Double = 5.92
  var seconds: Double?
  var outputDirectory = "out"
}

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}

func format(_ value: Double, _ digits: Int = 2) -> String {
  String(format: "%.\(digits)f", value)
}

var options = Options()
var arguments = Array(CommandLine.arguments.dropFirst())
var index = 0
while index < arguments.count {
  let argument = arguments[index]
  switch argument {
  case "--model":
    index += 1
    guard index < arguments.count else { fail("--model 需要一个值") }
    options.model = arguments[index]
  case "--model-path":
    index += 1
    guard index < arguments.count else { fail("--model-path 需要一个值") }
    options.modelPath = arguments[index]
  case "--threads":
    index += 1
    guard index < arguments.count, let value = Int(arguments[index]) else {
      fail("--threads 需要一个整数")
    }
    options.threads = value
  case "--provider":
    index += 1
    guard index < arguments.count else { fail("--provider 需要一个值") }
    options.provider = arguments[index]
  case "--chunked":
    options.chunked = true
  case "--both":
    options.chunked = true
    options.both = true
  case "--chunk-seconds":
    index += 1
    guard index < arguments.count, let value = Double(arguments[index]), value > 0 else {
      fail("--chunk-seconds 需要一个正数")
    }
    options.chunkSeconds = value
  case "--seconds":
    index += 1
    guard index < arguments.count, let value = Double(arguments[index]) else {
      fail("--seconds 需要一个数字")
    }
    options.seconds = value
  case "--out":
    index += 1
    guard index < arguments.count else { fail("--out 需要一个目录") }
    options.outputDirectory = arguments[index]
  case "-h", "--help":
    print(
      """
      用法: separation-check [音频文件] [选项]

        --model uvr|mdxdirect|spleeter|htdemucs   默认 uvr
        --model-path PATH      模型路径（UVR: .onnx；HTDemucs: .mlpackage）
        --threads N            默认 4
        --provider cpu|coreml  默认 cpu
        --chunked              只跑分块 + 交叉淡化
        --both                 整首与分块都跑，并比较 SNR
        --chunk-seconds N      分块窗口秒数，默认 5.92
        --seconds N            只处理前 N 秒
        --out DIR              输出目录，默认 out
      """)
    exit(0)
  default:
    if argument.hasPrefix("-") {
      fail("未知参数：\(argument)")
    }
    options.input = argument
  }
  index += 1
}

// MARK: - Helpers

func modelURL(path: String) -> URL {
  if path.hasPrefix("/") {
    return URL(fileURLWithPath: path)
  }
  return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(path)
}

func makeBackend() throws -> any SeparationBackend {
  let start = CFAbsoluteTimeGetCurrent()

  if options.model == "mdxdirect" {
    let path =
      options.modelPath
      ?? "App/Resources/Models/UVR_MDXNET_3_9662.onnx"
    let backend = try MDXDirectBackend(modelURL: modelURL(path: path))
    print(
      "model=\(backend.displayName) provider=\(backend.providerDescription) "
        + "init=\(format(CFAbsoluteTimeGetCurrent() - start, 2))s")
    return backend
  }

  if options.model == "htdemucs" {
    guard #available(macOS 14.0, *) else {
      fail("HTDemucs CoreML 需要 macOS 14+")
    }
    let path =
      options.modelPath
      ?? "App/Resources/Models/htdemucs/HTDemucs_CoreML_FP16.mlpackage"
    let backend = try CoreMLDemucsBackend(modelURL: modelURL(path: path))
    print(
      "model=\(backend.displayName) provider=\(backend.providerDescription) "
        + "init=\(format(CFAbsoluteTimeGetCurrent() - start, 2))s")
    return backend
  }

  let model: SherpaModel
  switch options.model {
  case "uvr":
    let path = options.modelPath ?? "App/Resources/Models/UVR_MDXNET_3_9662.onnx"
    model = .uvr(path: modelURL(path: path).path)
  case "spleeter":
    let base = options.modelPath ?? "App/Resources/Models/spleeter"
    let directory = modelURL(path: base)
    model = .spleeter(
      vocals: directory.appendingPathComponent("vocals.fp16.onnx").path,
      accompaniment: directory.appendingPathComponent("accompaniment.fp16.onnx").path
    )
  default:
    fail("未知模型：\(options.model)")
  }

  let backend = try SherpaBackend(
    model: model,
    numThreads: options.threads,
    preferredProvider: options.provider,
    debug: true
  )
  print("model=\(backend.displayName) provider=\(backend.providerDescription) "
    + "threads=\(options.threads) init=\(format(CFAbsoluteTimeGetCurrent() - start, 2))s")
  return backend
}

func writeStems(
  vocals: StereoBuffer,
  accompaniment: StereoBuffer,
  suffix: String
) throws {
  let outputDirectory = URL(fileURLWithPath: options.outputDirectory)
  try FileManager.default.createDirectory(
    at: outputDirectory,
    withIntermediateDirectories: true
  )
  let vocalsURL = outputDirectory.appendingPathComponent("vocals\(suffix).wav")
  let accompanimentURL = outputDirectory.appendingPathComponent("accompaniment\(suffix).wav")
  let start = CFAbsoluteTimeGetCurrent()
  try AudioFileIO.write(vocals, to: vocalsURL)
  try AudioFileIO.write(accompaniment, to: accompanimentURL)
  print("wrote \(vocalsURL.path)")
  print("wrote \(accompanimentURL.path) in \(format(CFAbsoluteTimeGetCurrent() - start, 2))s")
}

func snr(reference: StereoBuffer, test: StereoBuffer) -> Double {
  let frames = min(reference.frameCount, test.frameCount)
  guard frames > 0 else { return 0 }
  var signal = 0.0
  var noise = 0.0
  for i in 0..<frames {
    let rl = Double(reference.left[i])
    let rr = Double(reference.right[i])
    let tl = Double(test.left[i])
    let tr = Double(test.right[i])
    signal += rl * rl + rr * rr
    let dl = rl - tl
    let dr = rr - tr
    noise += dl * dl + dr * dr
  }
  guard noise > 0, signal > 0 else { return .infinity }
  return 10 * log10(signal / noise)
}

// MARK: - Main

let inputURL = modelURL(path: options.input)
guard FileManager.default.fileExists(atPath: inputURL.path) else {
  fail("找不到音频：\(inputURL.path)\n请先运行 scripts/download_models.sh")
}

print("input=\(inputURL.path)")
let loadStart = CFAbsoluteTimeGetCurrent()
var source = try AudioFileIO.load(url: inputURL)
if let seconds = options.seconds {
  source = source.fitted(to: Int(seconds * Double(source.sampleRate)))
}
print(
  "decoded \(source.frameCount) frames (\(format(source.duration))s @ \(source.sampleRate) Hz) "
    + "in \(format(CFAbsoluteTimeGetCurrent() - loadStart, 2))s")

let backend = try makeBackend()
let chunkFrames =
  backend.preferredChunkFrames ?? Int((options.chunkSeconds * 44_100).rounded())
let overlapFrames = backend.preferredOverlapFrames ?? chunkFrames / 4
let separator = ChunkedSeparator(
  backend: backend,
  chunkFrames: chunkFrames,
  overlapFrames: overlapFrames
)
print(
  "chunk=\(separator.chunkFrames) frames (\(format(separator.chunkSeconds))s) "
    + "overlap=\(separator.overlapFrames) frames "
    + "step=\(separator.stepFrames) frames (\(format(separator.stepSeconds))s)"
    + (backend.preferredChunkFrames == nil ? "" : " [fixed-window]"))

var wholeVocals: StereoBuffer?
var wholeAccompaniment: StereoBuffer?

do {
  if backend.preferredChunkFrames != nil {
    print("\n— fixed-window backend: whole-file mode unavailable, running chunked —")
  } else if !options.chunked || options.both {
    print("\n— whole-file separation —")
    let start = CFAbsoluteTimeGetCurrent()
    let result = try backend.separate(source)
    let elapsed = CFAbsoluteTimeGetCurrent() - start
    let fadedVocals = result.vocals.mutedEdges()
    let fadedAccompaniment = result.accompaniment.mutedEdges()
    wholeVocals = fadedVocals
    wholeAccompaniment = fadedAccompaniment
    let rtf = elapsed / source.duration
    print(
      "elapsed=\(format(elapsed))s audio=\(format(source.duration))s RTF=\(format(rtf, 3)) "
        + "speed=\(format(rtf > 0 ? 1 / rtf : 0))x")
    try writeStems(vocals: fadedVocals, accompaniment: fadedAccompaniment, suffix: "")
  }

  if options.chunked || backend.preferredChunkFrames != nil {
    print(
      "\n— chunked separation (\(format(separator.chunkSeconds))s window, 25% overlap) —")
    let start = CFAbsoluteTimeGetCurrent()
    var vocals: [StereoBuffer] = []
    var accompaniment: [StereoBuffer] = []
    var chunkTimes: [Double] = []

    try separator.run(source: source) { chunk in
      vocals.append(chunk.vocals)
      accompaniment.append(chunk.accompaniment)
      chunkTimes.append(chunk.inferenceSeconds)
      print(
        "  chunk @ \(format(Double(chunk.startFrame) / 44_100))s "
          + "emit=\(format(chunk.duration))s infer=\(format(chunk.inferenceSeconds, 3))s")
    }

    let elapsed = CFAbsoluteTimeGetCurrent() - start
    let vocalsBuffer = StereoBufferAssembler.concatenate(vocals)
    let accompanimentBuffer = StereoBufferAssembler.concatenate(accompaniment)
    guard vocalsBuffer.frameCount == source.frameCount else {
      fail("分块输出帧数 \(vocalsBuffer.frameCount) != 输入 \(source.frameCount)")
    }
    print(
      "chunks=\(chunkTimes.count) total=\(format(elapsed))s "
        + "audio=\(format(source.duration))s RTF=\(format(elapsed / source.duration, 3)) "
        + "speed=\(format(elapsed > 0 ? source.duration / elapsed : 0))x")
    print(
      "frames match: \(vocalsBuffer.frameCount) == \(source.frameCount) ✓ "
        + "peak vocals=\(format(Double(vocalsBuffer.peak), 3))")

    try writeStems(
      vocals: vocalsBuffer,
      accompaniment: accompanimentBuffer,
      suffix: "-chunked"
    )


    if let wholeVocals, let wholeAccompaniment {
      print(
        "SNR vs whole-file: vocals=\(format(snr(reference: wholeVocals, test: vocalsBuffer), 1)) dB "
          + "accompaniment=\(format(snr(reference: wholeAccompaniment, test: accompanimentBuffer), 1)) dB")
    }
  }
} catch {
  fail("失败：\(error.localizedDescription)")
}
