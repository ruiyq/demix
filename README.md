# Demix — iOS 端侧歌曲人声 / 伴奏分离 Demo

选一首歌，在 iPhone 上本地跑人声/伴奏分离，缓冲 1 个步进后连续播放，可实时切换 **原声 / 人声 / 伴奏**（原声 = 两轨同时混音）。

默认模型是 **UVR MDX-Net 3（28 MB ONNX）**，直连 ONNX Runtime + **CoreML EP** 推理（一块 5.92 s，一次模型调用）；另附 **Spleeter fp16**（sherpa/CPU）快速兜底和 **HTDemucs** 高质量模式。

> 结论先行：社区**没有可直接使用的 INT8 Demucs 权重**；本 demo 用 dexxdean 的 FP16 HTDemucs（约 233 MB、10 s 窗口、CPU+GPU），按“首窗延迟 + 分块流式”播放，同时保留整首预渲染模式。UVR/Spleeter 继续作为低延迟/快速链路。

![macOS 验证运行截图](docs/macos-demo.png)

---

## 快速开始

```bash
git clone <your-private-repo-url> demix
cd demix

# 0. 模型权重在 Git LFS 里；如果 clone 时没有自动拉取
git lfs install
git lfs pull

# 1. 预编译推理二进制 xcframework（约 350 MB，只需一次）
bash scripts/download_binaries.sh

# 2. 测试音频（模型已随仓库提供；脚本会校验并跳过已有模型）
bash scripts/download_models.sh

# 可选：HTDemucs 高质量后端（已随仓库提供；没有 LFS 时用此脚本拉取）
bash scripts/download_htdemucs.sh

# 3. 生成 Xcode 工程（仓库里已带 Demix.xcodeproj，改 project.yml 后才需要）
bash scripts/setup_xcodegen.sh
Tools/xcodegen generate

# 4. 真机部署（把 UDID / Team ID 换成你自己的）
make devices
export DEVICE_ID=<UDID>
export TEAM_ID=<Apple_Team_ID>
make install     # 构建 + 自动续签 profile + 安装
make run         # 安装后启动（手机需解锁）
```

> 模型权重通过 **Git LFS** 存放在 `App/Resources/Models/`（UVR 28 MB、Spleeter 2×19 MB、
> HTDemucs 约 233 MB）；clone 后如果模型为空，执行 `git lfs install && git lfs pull`。
> `Vendor/SherpaOnnx/artifacts` 里的 xcframework、MUSDB18-HQ、构建产物和 Python venv
> 仍不包含，由脚本下载/本地生成。没有 `DEVICE_ID`/`TEAM_ID` 时 `make install` 会给出明确错误。

也可以 `open Demix.xcodeproj`，但本机 Xcode 27.2 的 GUI 需要 macOS 26.6（详见下文“真机部署”）；没有 GUI 时上面的 `make` 目标已覆盖全流程。

App 里点“选择歌曲”导入 wav/mp3/m4a。UVR 直连 CoreML EP 首窗约 1–2 s（之后每窗约 0.2 s），Spleeter 约 0.5 s，HTDemucs 首窗约 1 s 但首次加载需要编译/预热。

### 环境要求

- macOS + Xcode（开发时用 Xcode 27.2 CLI 构建 iOS 26 SDK；Xcode 15 也能构建
  macOS target，详见“真机部署”）。
- Apple ID / 免费个人 Team 用于真机签名；**不要把 Team ID、UDID、证书提交到仓库**。
- 模型权重通过 Git LFS 提供；xcframework 不进仓库，首次运行 `download_binaries.sh`。
- 没装 Git LFS 时可以先 `brew install git-lfs && git lfs install`，或运行 `download_*` 脚本。
- 本机没有 iOS 模拟器 runtime，运行 App 需要连接 iPhone。

### 真机部署

前提：iPhone 已连线并配对、开发者模式已开启、Apple ID 已登录（免费个人团队即可）。

```bash
make devices    # 复制输出里的 Identifier 作为 DEVICE_ID
export DEVICE_ID=<UDID>
export TEAM_ID=<Apple_Team_ID>
make install    # 构建 + 自动续签 profile + 安装
make run        # 安装后启动（手机需解锁）
```

- **首次安装后**需在手机上信任证书：设置 → 通用 → VPN 与设备管理 → 开发者 App → `Apple Development: <Apple ID>` → 信任。
- **免费证书 7 天过期**，到期后 App 打不开；重跑 `make install` 会自动续 profile，无需重新登录。
- 换设备或换团队：重新 `make devices`，然后 `DEVICE_ID=... TEAM_ID=... make install`。
- 签名缓存放在 `~/Library/Caches/demix/DerivedData`，`make clean` 和重启都不会触发重新下载二进制产物。

往手机里放测试音频并自动跑一首（无需手点）：

```bash
export DEVELOPER_DIR=/Applications/Xcode-27.2.app/Contents/Developer
xcrun devicectl device copy to --device "$DEVICE_ID" \
  --domain-type appDataContainer --domain-identifier com.example.demix \
  --source Samples/qi-feng-le-zh.wav --destination Documents/qi-feng-le-zh.wav

xcrun devicectl device process launch --console \
  --device "$DEVICE_ID" \
  -e '{"DEMIX_MODEL":"uvr","DEMIX_AUTOLOAD_NAME":"qi-feng-le-zh.wav","DEMIX_AUTOPLAY":"1"}' \
  com.example.demix
```

`DEMIX_MODEL` 取 `uvr` / `spleeter` / `htdemucs`（默认 uvr）。`DEMIX_AUTOLOAD_NAME` 会在 App 的 Documents 目录里找文件（`DEMIX_AUTOLOAD` 也可以直接给绝对路径）；`DEMIX_MDX_CPU=1` 可让 UVR 直连后端强制走 CPU。

### macOS 验证目标

同一份 SwiftUI 代码带了一个 `DemixMac` target，方便在没有 iOS runtime 的机器上验证整条链路：

```bash
export TEAM_ID=<Apple_Team_ID>   # Mac target 签名需要（麦克风 TCC）
make mac                         # 构建签名 Release DemixMac
make run-mac                     # 自动加载 Samples/qi-feng-le-zh.wav 并播放
```

也可以手动运行（用 `open` 而不是直接 exec，麦克风权限才会记在 App 自己名下）：

```bash
open -n .build/XcodeBuild/Build/Products/Release/DemixMac.app \
  --env DEMIX_AUTOLOAD=$PWD/Samples/qi-feng-le-zh.wav \
  --env DEMIX_AUTOPLAY=1
```

实测 macOS Release 版本可以正常加载 UVR 直连后端、完成 26 s 歌曲的分离并连续播放（整首约 0.56–0.65 s，RTF≈0.025，UI 约 40× 实时）。麦克风混音同样可用：`mic rms≈0.05`、`mix rms≈0.1`（伴奏静音时）。首次开启卡拉 OK 需在系统弹窗点“允许”。

---

## 架构

```
文件选择
  └─ AudioFileIO            解码 / 重采样到 44.1 kHz 立体声 Float32
      └─ ChunkedSeparator  5.92 s 或 12 s 窗口，25% overlap
          ├─ MDXDirectBackend    UVR，ORT + CoreML EP / CPU
          ├─ SherpaBackend       Spleeter，ONNX Runtime CPU
          ├─ CoreMLDemucsBackend HTDemucs，CoreML CPU+GPU
          └─ 交叉淡化 + 边缘静音
              └─ AudioPlayerEngine
                   两个 AVAudioPlayerNode（人声 / 伴奏）
                   → 各自 mixer → mainMixer → 扬声器
```

- **生产者**在后台线程连续分离，最多领先播放 60 s。
- **起播条件**：UVR 直连缓冲 1 个步进（4.44 s 内容，iPhone 约 0.6 s wall time）；HTDemucs 1 步（9 s）；Spleeter 默认 2 步。
- **缓冲不足**：播放自动暂停，补到 1 s 后继续；统计面板显示 RTF 和缓冲 ahead。
- **整首预渲染**：关闭流式起播，全部处理完再播放；现在主要作为高负载/发热时的兜底。
- **输出切换**：两路 player 同时调度，只改 mixer 音量，不重启播放；「原声」= 人声与伴奏同时打开。「模型输出」音量滑杆跟随当前选择（原声/人声/伴奏），原声时同时作用于两轨；麦克风音量独立控制再混音。

### 关键文件

| 路径 | 作用 |
|---|---|
| `Packages/DemixCore/Sources/DemixCore/ChunkedSeparator.swift` | 分块、25% overlap、交叉淡化、首尾去 click |
| `Packages/DemixCore/Sources/DemixCore/MDXDirectBackend.swift` | UVR 直连 ORT + vDSP，核心在 `Sources/CMDX` |
| `Packages/DemixCore/Sources/DemixCore/SherpaBackend.swift` | sherpa-onnx 封装，Spleeter |
| `Packages/DemixCore/Sources/DemixCore/AudioFileIO.swift` | 解码 / 重采样 / 写 WAV |
| `App/Demix/PlayerModel.swift` | 生产者-消费者、缓冲、预渲染、状态机 |
| `App/Demix/AudioPlayerEngine.swift` | AVAudioEngine 双 player + 原声/人声/伴奏音量 |
| `Packages/DemixCore/Sources/SeparationCheck/main.swift` | macOS 命令行基准 / 管线验证 |

---

## 卡拉 OK（麦克风混音）

打开 App 里的「麦克风混音（卡拉 OK）」后，信号链是：

```
captureEngine.inputNode ──AVAudioSinkNode（512 帧）──▶ AVAudioConverter（48 kHz 单声道 → 44.1 kHz 立体声）
                                                              └──▶ playbackEngine.micPlayer ──▶ micMixer ──▶ mainMixer
```

采集和播放使用**两个独立的 `AVAudioEngine`**：采集引擎只负责 input + sink，播放引擎负责 stems 和 micPlayer。这样开启/关闭卡拉 OK 不会重排或 reset 播放图，避免 `AVAudioPlayerNode` 抛 `player did not see an IO cycle`。与分离出的伴奏混合播放，并自动切到伴奏轨。

「模型输出」滑杆跟随当前输出（原声/人声/伴奏），「麦克风」滑杆只调麦克风再混音；两个滑杆始终可调（0–100%，记忆在 `UserDefaults`），麦克风音量在卡拉 OK 关闭时只保存设置、不产生声音。

- **不要把 `inputNode` 直接 connect 到 mixer**：在 macOS 上这样不会拉流（采样恒 0）。另外 macOS 的 `installTap` 虽然请求 512 帧，实际会按约 4800 帧（48 kHz 下 100 ms）回调，是之前监听延迟过大的主因；现在用 `AVAudioSinkNode`，实测 512 帧。
- 会话切到 `.playAndRecord`（`defaultToSpeaker` + `allowBluetoothA2DP`），IO buffer 5 ms。
- **耳机路径不需要 AEC**；外放会啸叫且麦克风会二次拾取伴奏，当前未启用 `setVoiceProcessingEnabled`（VPIO），界面会提示插耳机。
- 切换到 `.playAndRecord` 可能触发 `AVAudioEngineConfigurationChange` 并停掉播放引擎；引擎监听该通知并自动重启，否则表现为“进度条不动、没有声音”（played 恒为 0）。
- **macOS 必须使用正式签名**（`make mac` 现在会用 Apple Development 证书签名）：未签名/ad-hoc 构建无法稳定匹配 TCC 的麦克风授权，表现为采样全 0。首次运行会弹权限框，点“允许”；之后授权按 team + bundle id 保持。`make run-mac` 通过 `open` 启动，让权限记在 App 自己名下。
- 开启/关闭卡拉 OK 只启动/停止独立的 capture engine，不再暂停或重排播放。
- 麦克风采集会增加音频线程负载；UVR 直连 CoreML 单窗约 0.2 s，仍有充足余量，但长唱注意发热降频。
- sink 实测 512 帧（48 kHz 约 10.7 ms），非蓝牙总延迟约 20–40 ms。若输入是 MacBook 麦克风、输出是 USB 耳机，两个设备时钟不同，建议在系统设置里把输入也切到耳机麦克风，减少抖动/漂移。**蓝牙 A2DP/HFP 输出本身有 100–300 ms 延迟**，是监听滞后的主因；UI 会显示实际输入/输出路由和 `outputLatency`，建议有线耳机或 LE Audio。
- 当前会话是 `.playAndRecord` + `.defaultToSpeaker` + `.allowBluetoothA2DP`，**没有 `.allowBluetooth`/HFP，也没有 `setPreferredInput`**。因此连接 AirPods 时通常是 **A2DP 输出 + iPhone 内置麦克风**，并不是耳机麦克风；具体以 UI 的“输入：…”为准。若强制用耳机麦克风，需要开 HFP 并 `setPreferredInput`，会切到 8/16 kHz、延迟更高，卡拉 OK 不推荐。

## HTDemucs 高质量后端（10 s 窗口，可流式）

![HTDemucs 流式运行截图](docs/htdemucs-demo.png)

- 模型：社区 [dexxdean/htdemucs-coreml](https://huggingface.co/dexxdean/htdemucs-coreml) 的 FP16 包，`HTDemucs_CoreML_FP16.mlpackage`，解压后约 233 MB，MIT 许可。上一版用的 mlboydaisuke 混合频域/时域包会被听到明显杂音，已弃用。
- 输入/输出：10 s、44.1 kHz 立体声；输入 `audio` `[1,2,441000]`，输出 `sources` `[1,4,2,441000]`，顺序为 `[vocals, drums, bass, other]`。STFT/iSTFT 和 Transformer 全部在图内，Swift 侧只做拼装。
- 计算单元用 `.cpuAndGPU`（模型 README 明确说明 ANE 不稳定）；要求 **iOS 17 / macOS 14**。
- **流式策略**：首窗 10 s 处理后输出前 9 s，立即开始播放；后台继续按 9 s 步进处理。播放只需要领先 1 个步进（9 s buffer），稳定时单窗约 1 s，8× 余量。
- **为什么不能更低延迟**：HTDemucs 是非因果模型，必须看完整 10 s 窗口才能输出对应片段；10 s 是算法 lookahead。要更低只能换真正的流式模型（HS-TasNet / RT-STT）。
- 也保留「整首预渲染」开关：全部处理完再播放，适合 iPhone 性能不足/发热降频时兜底。
- 输出只暴露 **人声 / 伴奏**：伴奏 = drums + bass + other 混音；「原声」仍是原始混音。两轨按同一增益归一化，避免叠加后削波。
- App bundle 增加约 233 MB；首次使用需要编译 CoreML 包；加载模型时会做一次静音 warm-up，把首次 10× 冷启动耗时挪到「加载模型…」阶段，之后第一窗就是正常速度。

M1 Pro 实测（26.1 s 测试曲，CPU+GPU）：

| 项 | 数值 |
|---|---:|
| 首次 CoreML 编译（仅第一次） | ≈ 29 s |
| 模型加载 + warm-up（每次进程） | ≈ 12 s |
| 单窗 10 s 推理（稳定后） | 1.0–1.05 s |
| 整首处理（3 个窗口） | 3.1 s |
| RTF | 0.12（≈8× 实时） |
| 起播 | 首窗 1 s + 9 s 输出 buffer，模型加载完成后几乎立即开始 |
| 重建误差 | SNR **30.0 dB**，corr **0.9995** |
| 输出归一化增益 | 0.883（最大 stem 峰值 1.109） |

> iPhone 16 实测（同一 10 s 窗口）：单窗 1.051 / 1.028 / 1.031 s，整首 3.1 s，RTF 0.12（8.4×），与 M1 Pro 基本一致；首次安装后的 CoreML 编译未单独计时（Mac 参考 ≈29 s）。

模型转换与 Swift 参考来自 dexxdean（MIT）；原始 HTDemucs 权重 © Meta Platforms，MIT。

## MDX 直连后端（已接入 App）

UVR 现在走 `MDXDirectBackend`：C++ target `CMDX` 直接调用 ONNX Runtime C API + vDSP，绕过 sherpa-onnx 的 UVR 分块实现。

```
5.92 s 窗口 → vDSP STFT → 一次 ORT run [1,4,2048,256]
            → vDSP iSTFT → vocals / accompaniment
```

- 一块只做一次模型调用；sherpa 会把同一个 5.92 s 块拆成两个 `gen_size` 段并 padding。
- App 里 UVR 固定 `5.92 s` 窗口 / `4.44 s` 步进，`supportsStreaming=true`；Spleeter 仍走 sherpa，HTDemucs 仍走 CoreML。
- 原型工具保留在 `Tools/mdx_proto/`，用于独立 benchmark：

```bash
bash Tools/mdx_proto/build.sh
MDX_COREML=1 ./Tools/mdx_proto/mdx_proto \
  App/Resources/Models/UVR_MDXNET_3_9662.onnx \
  Samples/qi-feng-le-zh.wav /tmp/mdx_coreml

# 等价 App backend 的 CLI
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift run -c release --package-path Packages/DemixCore separation-check \
  Samples/qi-feng-le-zh.wav --model mdxdirect
```

### M1 Pro（26.1 s 测试曲）

| 方式 | 总耗时 | RTF | 相对实时 |
|---|---:|---:|---:|
| sherpa UVR 分块 | 16.5 s | 0.634 | 1.6× |
| 直连 ORT CPU 4 线程 | 4.84 s | 0.186 | 5.4× |
| **直连 ORT + CoreML EP** | **0.59 s** | **0.023** | **44.3×** |

- 单窗：CPU 约 0.8 s；CoreML EP 稳定后约 **65 ms**；STFT+iSTFT 约 15 ms。
- Debug App 的 C++ 未开 `-O3`，单窗约 220 ms、RTF 0.11；Release/CLI 单窗约 65–100 ms、RTF 0.02–0.025。Xcode 15 的 `DemixMac` Release 曾因 CoreML float16 输出的 Swift `Float16` 初始化失败，现已改用 vImage 转换，Release 可正常构建。
- **数值验证**：Mac CoreML EP 与 CPU 输出 SNR **126 dB**；直连与 sherpa 分块约 21 dB（差异来自 sherpa 两段拼接）；直连的 vocals+accompaniment 精确等于输入。

### iPhone 16（iOS 26.4.2，A18）

同一首 26.1 s 测试曲，固定 `5.92 s` 窗口 / `4.44 s` 步进：

| 模式 | 单窗 5.92 s 推理 | 整首 | 整首 RTF |
|---|---:|---:|---:|
| 直连 ORT **CPU**（`DEMIX_MDX_CPU=1`） | 1.29–1.39 s | ≈ 8.1 s | ≈ 0.31 |
| **直连 ORT + CoreML EP**（默认） | 首窗 0.57 s，之后 0.22 s | ≈ 1.7 s | ≈ 0.064 |

- CoreML EP 稳态单窗 RTF ≈ 0.037；上表整首 RTF 含首窗编译。播放均无缓冲。
- 已用 `AddFreeDimensionOverrideByName("batch_size", 1)` 在 ORT session 层把 UVR 模型的动态 batch 固定为 1（无需改 28 MB 的 ONNX 文件）：iPhone 的 `E5RT input has unbounded dimension` 警告消失，首窗编译从 1.08 s 降到 0.57 s；稳态 0.22 s 与之前基本一致（差异在噪声范围）。

- 与旧 sherpa UVR（RTF 0.80）相比，iPhone 直连 CPU 已约 2.6×，CoreML EP 约 10×。
- 结论：MDX 的瓶颈不是 FFT（STFT ~15 ms），而是 sherpa 的分段/调度；直连 + CoreML EP 比换 PFFFT 收益大得多。

## 实测数据

测试音频：`qi-feng-le-zh.wav`，26.1 s，44.1 kHz 立体声。

### Apple M1 Pro（10 核 / 32 GB，macOS 14.8.5）

| 模式 | 总耗时 | RTF | 相对实时 |
|---|---:|---:|---:|
| UVR 整首一次推理（sherpa 对照） | 6.9 s | 0.263 | 3.8× |
| UVR 5.92 s 窗口（sherpa 分块） | 17.0 s | 0.650 | 1.54× |
| UVR 12 s 窗口（sherpa） | 9.7 s | 0.371 | 2.70× |
| **UVR 直连 ORT CPU（5.92 s 一块一次）** | **4.84 s** | **0.186** | **5.4×** |
| **UVR 直连 ORT + CoreML EP（默认）** | **0.59 s** | **0.023** | **44.3×** |
| Spleeter fp16，12 s 窗口 | 1.5 s | 0.058 | 17.1× |
| **HTDemucs FP16，10 s 窗口 / 9 s 步进** | **3.1 s\*** | **0.12\*** | **8.1×\*** |

- 分块（12 s 窗口）与整首推理相比：人声 **SNR 22.7 dB**、伴奏 **21.4 dB**，交叉淡化有效。
- UVR 分块比整首慢，是因为 sherpa-onnx 每个 MDX 窗口内部会再切成固定大小的段；**直连 ORT 一块只跑一次模型**，Release 下 0.56 s/整首。
- 预构建的 sherpa-onnx 静态库里**带 `CoreMLExecutionProvider`**；但 sherpa 的 UVR + coreml 在真机会被系统 SIGKILL，Spleeter + coreml 与 CPU 同速。直连 ORT 的 UVR + CoreML EP 在 macOS 稳定，数值与 CPU 一致（SNR 126 dB）。
- 窗口选 12 s 只对 Spleeter 生效；UVR 直连固定 5.92 s / 4.44 s 步进。
- `*` HTDemucs 的 3.1 s / RTF 0.12 是**预热后**的整首处理（3 个 10 s 窗，单窗 1.0–1.05 s），不含首次 CoreML 编译（≈29 s）和每次进程加载 + warm-up（≈12 s）；首窗后才起播，算法 lookahead 10 s。
- HTDemucs 的 `vocals + accompaniment` 对原曲重建：**SNR 30.0 dB、corr 0.9995**（与 UVR 的 chunk SNR 不是同一指标）。详见下方“HTDemucs 高质量后端”小节。

### iPhone 16（iOS 26.4.2，A18；sherpa UVR/Spleeter 对照，HTDemucs CPU+GPU）

下面两行是 **sherpa 版 UVR/Spleeter** 的对照数据（直连 UVR 的 iPhone 数据见上方“MDX 直连后端”）。同样的 `5.92 s` 窗口 / 25% overlap（步进 4.44 s）：

| 模型 | 每步进 4.44 s 的推理耗时 | 整体 RTF | 全曲分离耗时 | 起播延迟 |
|---|---:|---:|---:|---:|
| **UVR MDX-Net 3**（sherpa 对照） | 3.12 / 3.41 / 3.47 / 3.58 / 3.68 / 3.73 s | **0.80** | 21.0 s | ≈ 6.5 s |
| **Spleeter fp16** | 0.23 / 0.20 / 0.19 / 0.20 / 0.21 / 0.21 s | **0.048** | 1.25 s | ≈ 0.5 s |

HTDemucs 固定 `10.00 s` 窗口 / `9.00 s` 步进，真机实测：

| 项 | iPhone 16 实测 |
|---|---:|
| 单窗 10 s 推理 | 1.051 / 1.028 / 1.031 s |
| 26.1 s 整首处理 | **≈ 3.1 s** |
| RTF | **0.12（≈8.4× 实时）** |
| 起播 | 首窗后；本次启动到 `playback started` 约 6 s（模型已缓存/预热） |
| 播放 | 无缓冲，`buf` 从 23.5 s 平滑降到 1.5 s |

`devicectl --console` 抓到的 HTDemucs 逐窗日志：

```
[Demix] starting: duration=26.1s window=10.00s prebuffer=9.00s preRender=false
[Demix] chunk @ 0.00s emit=9.00s infer=1.051s
[Demix] playback started, buffered=9.0s
[Demix] chunk @ 9.00s emit=9.00s infer=1.028s
[Demix] chunk @ 18.00s emit=8.10s infer=1.031s
[Demix] producer finished
```

> iPhone 16 与 M1 Pro 基本一致，CPU+GPU 端侧可以轻松跑 8× 实时；首次安装后的 CoreML 编译没有单独计时（Mac 参考 ≈29 s），本次启动已走缓存/预热路径。

`devicectl --console` 抓到的 **sherpa UVR** 逐块日志（对照）：

```
[Demix] backend ready: UVR MDX-Net 3, provider=cpu, threads=4
[Demix] starting: duration=26.1s window=5.92s prebuffer=8.88s preRender=false
[Demix] chunk @ 0.00s emit=4.44s infer=3.118s
[Demix] chunk @ 4.44s emit=4.44s infer=3.405s
[Demix] playback started, buffered=8.9s
[Demix] chunk @ 8.88s emit=4.44s infer=3.465s
[Demix] chunk @ 13.32s emit=4.44s infer=3.583s
[Demix] chunk @ 17.76s emit=4.44s infer=3.677s
[Demix] chunk @ 22.20s emit=3.90s infer=3.733s
[Demix] producer finished
```

结论：

- **App 默认的 UVR 直连后端**已在 iPhone 16 实测：CPU 单窗 1.29–1.39 s（RTF≈0.31），**CoreML EP 单窗 0.22 s（稳态 RTF≈0.037，整首约 1.7 s）**，播放无缓冲。
- **sherpa UVR 对照**只有 RTF 0.80；直连 CPU 已约 2.6×，CoreML EP 约 10×。
- **Spleeter 快约 16×**（RTF 0.048），起播几乎无感；音质弱于 MDX-Net，适合快速预览或低电量兜底。
- 直连 UVR 的起播只缓冲 1 个步进（4.44 s 内容，iPhone 约 0.6 s wall time）；sherpa UVR 仍按 2 步，约 6.5 s。
- **12 s 窗口只适用于 sherpa/Spleeter**；UVR 直连固定 5.92 s / 4.44 s。
- **CoreML EP**：sherpa 的 UVR + coreml 会被系统 SIGKILL；**直连 ORT 的 UVR + CoreML EP 在 iPhone 16 正常**。已用 ORT free-dimension override 把 `batch_size` 固定为 1，`E5RT input has unbounded dimension` 警告消失，首窗编译从 1.08 s 降到 0.57 s。

直连 UVR CoreML EP 真机日志：

```
[MDXDirect] session ready: CoreML EP (CPU+GPU)
[Demix] starting: duration=26.1s window=5.92s prebuffer=4.44s preRender=false
[Demix] chunk @ 0.00s emit=4.44s infer=0.571s
[Demix] playback started, buffered=4.4s
[Demix] chunk @ 4.44s emit=4.44s infer=0.228s
[Demix] chunk @ 8.88s emit=4.44s infer=0.226s
[Demix] chunk @ 13.32s emit=4.44s infer=0.203s
[Demix] chunk @ 17.76s emit=4.44s infer=0.203s
[Demix] chunk @ 22.20s emit=3.90s infer=0.209s
[Demix] producer finished
```

### 复现命令

```bash
# 整首 + 分块对比，打印 SNR
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift run --package-path Packages/DemixCore separation-check \
  Samples/qi-feng-le-zh.wav --model uvr --both --chunk-seconds 12

# 只跑分块，输出到 out/
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift run --package-path Packages/DemixCore separation-check \
  Samples/qi-feng-le-zh.wav --model uvr \
  --chunked --chunk-seconds 5.92 --threads 4

# UVR 直连 ORT + CoreML EP（App 默认路径）
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift run -c release --package-path Packages/DemixCore separation-check \
  Samples/qi-feng-le-zh.wav --model mdxdirect

# HTDemucs（10 s 固定窗口；首次会编译 CoreML，之后走缓存）
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift run --package-path Packages/DemixCore separation-check \
  Samples/qi-feng-le-zh.wav --model htdemucs
```

输出：`out/vocals*.wav`、`out/accompaniment*.wav`。

### 验证状态

- **CLI**：UVR/Spleeter 的整首与分块推理、帧数一致性、SNR、输出 WAV 均已验证；48 kHz 单声道 WAV 和 m4a/AAC 会自动重采样到 44.1 kHz 立体声后正常分离。
- **macOS App**：`DemixMac` 构建成功并实际运行；自动加载 26 s 测试歌曲，UVR 直连 CoreML EP 连续播放（Release 整首 0.56 s；Debug 单窗约 0.22 s），HTDemucs 首窗后流式播放（单窗约 1 s、RTF 0.12，见 HTDemucs 截图）。
- **iOS App**：已用 Xcode 27.2 编译、免费个人团队签名，安装并在 **iPhone 16（iOS 26.4.2）** 上实跑；UVR 直连 CPU/CoreML EP、Spleeter、HTDemucs 都完成了 26.1 s 歌曲的连续分离播放。UVR 直连 CoreML 单窗约 0.22 s、整首约 1.7 s；HTDemucs 单窗 1.03–1.05 s、整首 3.1 s。构建 / 安装：
  ```bash
  make install   # xcodebuild -allowProvisioningUpdates + devicectl install
  make run       # 安装后启动（手机需解锁）
  ```
- **链接说明**：onnxruntime 1.28.2 的静态库引用了新版 CoreML 的 `MLComputePlan` / `MLOptimizationHints`，Xcode 15 的 SDK stub 未导出，因此 App/CLI 加了 `-Wl,-undefined,dynamic_lookup`。用 Xcode 27.2 构建时这个 flag 已非必需（会报 `-undefined dynamic_lookup is deprecated on iOS` 警告），保留不影响功能。直连 UVR 默认使用 CoreML EP（CPU+GPU），`DEMIX_MDX_CPU=1` 可退回 CPU。正式分发前建议换用与工具链匹配的 onnxruntime 构建。

---

## CLI 参数

```
用法: separation-check [音频文件] [选项]

  --model uvr|mdxdirect|spleeter|htdemucs   默认 uvr
  --model-path PATH      模型路径（UVR/mdxdirect: .onnx；HTDemucs: .mlpackage）
  --threads N            默认 4（sherpa 路径）
  --provider cpu|coreml  sherpa 的 provider；mdxdirect 默认走直连 ORT CoreML EP
  --chunked              跑分块 + 交叉淡化
  --both                 整首与分块都跑，并比较 SNR
  --chunk-seconds N      分块窗口秒数，默认 5.92
  --seconds N            只处理前 N 秒
  --out DIR              输出目录，默认 out
```

---

## 模型与量化

| 模型 | 大小 | 说明 |
|---|---:|---|
| `UVR_MDXNET_3_9662.onnx` | 28 MB | 默认；人声 + 伴奏，fp32；直连 ORT + CoreML EP |
| Spleeter 2stems fp16 | 2 × 19 MB | 快速模式；fp16 权重 |
| Spleeter 2stems int8 | 46 MB 下载包 | 上游有量化版，可直接替换 |
| HTDemucs CoreML（dexxdean FP16） | 233 MB | 已集成；10 s 窗口、4 stem 合并为人声/伴奏；可流式（首窗延迟）/预渲染、iOS 17+、CPU+GPU |

关于 Demucs 和量化：

- 社区有 HTDemucs 的 [CoreML 转换](https://huggingface.co/mlboydaisuke/HTDemucs-CoreML) 和 [Swift 示例](https://github.com/john-rocky/CoreML-Models)，但只有 FP32/FP16，**没有可用的 INT8**。
- HTDemucs 已集成（dexxdean 10 s / FP16 / 233 MB / CPU+GPU），支持首窗后分块流式，也支持整首预渲染。
- UVR 官方未发布 INT8 MDX-Net。可选实验脚本：
  ```bash
  pip install onnx onnxruntime
  python3 scripts/quantize_mdx.py
  ```
  然后用 `--model-path ...int8.onnx` 对比，收益不一定明显（STFT 在模型外）。
- 想要更小更快，优先切 Spleeter（上游已有 int8 包）。

---

## Band-SCNet 训练框架

实时 MSS 候选模型 Band-SCNet（Interspeech 2025，causal，92 ms，2.59 M 参数，
MUSDB18-HQ SDR 7.79）的训练框架在
[`Training/band_scnet/`](Training/band_scnet/README.md)。

- **没有官方/社区预训练权重**；`Training/` 是基于 MIT 独立复现的训练代码，
  不是官方实现，真实 SDR 未验证。
- 已在本机 M1 Pro + PyTorch 2.8.0 上通过 `audit`、`train-smoke`、1 s MPS
  training step、ONNX export/ORT 检查；模型参数数 **2,591,062**。
- 正式训练建议 CUDA GPU；Mac MPS 只适合 smoke，11 s 长训会很慢。
- 数据使用 MUSDB18-HQ，仅研究用途；详见训练目录 README。

## 许可与来源

- [k2-fsa/sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) — Apache-2.0。`Vendor/SherpaOnnx` 是 v2.0.2 的裁剪副本，补了 `SourceSeparator` 等类型的 public 初始化器；详见 `Vendor/SherpaOnnx/NOTICE`。
- ONNX Runtime — MIT。
- UVR MDX-Net 权重来自 TRvlvr/model_repo；**分发前请自行确认模型许可**。
- HTDemucs CoreML 转换来自 [dexxdean/htdemucs-coreml](https://huggingface.co/dexxdean/htdemucs-coreml)（MIT）；原始 HTDemucs 权重 © Meta Platforms，MIT。
- Spleeter — MIT（Deezer）。
- `Samples/qi-feng-le-zh.wav` 来自 sherpa-onnx 发布页，仅用于本地测试，请勿随 App 分发。
- Band-SCNet 训练代码来自 alhadebe/band-scnet-reproduction（MIT）；论文 Yang et al., Interspeech 2025；没有训练权重。
- 完整第三方许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

---

## 已知限制

- 文件播放 + 麦克风卡拉 OK 混音；不做麦克风实时人声分离。真·低延迟人声隔离可另接 `AUSoundIsolation`（iOS 16+，约 40 ms，只出人声）。
- 没有拖动 seek；换歌 / 切换模型会重新开始。
- 整首解码进内存：4 分钟约 85 MB；整首预渲染再额外保存两条 stem（约 170 MB）。
- 固定 44.1 kHz；其他采样率在加载时重采样。
- sherpa 的 UVR + CoreML EP 会被系统 SIGKILL；直连 ORT 的 UVR + CoreML EP 在 Mac/iPhone 正常，`batch_size` 已通过 ORT override 固定为 1，E5RT 警告消失。
- UVR 直连固定 5.92 s 窗口；12 s 窗口只适用于 Spleeter。
- HTDemucs 固定 10 s 窗口：算法 lookahead 10 s，首窗后才能起播；CPU+GPU 稳定 RTF ≈ 0.12（M1 Pro），首次使用需约 29 s 编译 + 约 12 s 预热。不提供 4 stem 单独播放/导出，只输出人声与伴奏。
- HTDemucs 的 iPhone 16 单窗实测约 1.0 s（10 s 窗），不需要缓冲；首次安装后的 CoreML 编译未单独计时。

## 后续可做

- 4 stem 单独播放 / 导出（drums / bass / other / vocals）。
- Spleeter int8 默认化 + 手机端实测。
- 真·低延迟研究模型（HS-TasNet / RT-STT / Band-SCNet）。
- Band-SCNet 目前只搭了训练框架，下一步是 MUSDB18-HQ 训练/评估/ONNX 导出。
- 麦克风实时人声隔离（`AUSoundIsolation`）对照模式；当前已做麦克风混音，但未对麦克风信号做分离。
- HTDemucs 的 CoreML EP / ANE 兼容性调研（模型卡当前只支持 cpuOnly）。
