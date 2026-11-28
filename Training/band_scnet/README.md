# Band-SCNet Training Framework

这是给 MUSDB18-HQ 用的 Band-SCNet 训练/评估框架，基于 MIT 的独立复现
[alhadebe/band-scnet-reproduction](https://github.com/alhadebe/band-scnet-reproduction)，
对应论文：

> Junqi Yang et al., "Band-SCNet: A Causal, Lightweight Model for
> High-Performance Real-Time Music Source Separation", Interspeech 2025.
> [PDF](https://www.isca-archive.org/interspeech_2025/yang25d_interspeech.pdf)

**重要状态**

- **没有官方预训练权重**；上游复现也没有可用 checkpoint。
- 这是按论文描述做的 independent reproduction，部分结构/归一化/窗口是推断的，
  **不保证复现论文的 7.79 dB SDR**。
- 当前模型：causal、4 stem、44.1 kHz、4096/1024 STFT（92 ms 窗）、
  约 2.59 M 参数；论文 RTF 0.478 是 i7-13700H 单线程，不是手机数据。
- 训练数据 MUSDB18-HQ 仅用于研究；商用/再分发前请确认数据与模型权利。

---

## 1. 数据准备

MUSDB18-HQ 目录结构：

```text
MUSDB18-HQ/
  train/
    <track name>/
      mixture.wav
      vocals.wav
      drums.wav
      bass.wav
      other.wav
  test/
    <track name>/
      mixture.wav
      vocals.wav
      drums.wav
      bass.wav
      other.wav
```

要求 44.1 kHz stereo WAV。标准划分是 86 训练 / 14 验证（从 train 中取标准
validation 列表）/ 50 test。

先做数据检查（不会训练）：

```bash
python train.py --data /path/to/MUSDB18-HQ --check-data
# 期望: 86 training tracks, 14 validation tracks, 50 test tracks
```

---

## 2. 安装

```bash
cd Training/band_scnet

# macOS: 默认 PyPI torch 自带 MPS
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -U pip
pip install -r requirements.txt

# Linux + CUDA: 先装匹配的 torch wheel，再装 requirements
# pip install torch --index-url https://download.pytorch.org/whl/cu128
# pip install -r requirements.txt
```

依赖：**PyTorch 2.8.0**（已验证 M1 Pro MPS 前向+backward）、NumPy<2、soundfile、
TensorBoard、museval、onnx、onnxruntime。CUDA 上想把 ONNX 推理放 GPU，可另装
`onnxruntime-gpu`。

> 不要用 PyTorch 2.15 的 macOS 轮子跑这个模型：当前 MPS kernel 在
> PReLU/bmm/mm 上会抛 `MPSNDArray arrayViewWithShape` 异常。已在 2.8.0 上验证
> `audit` 和 `train-smoke`。

---

## 3. 不需要数据集的 smoke test

```bash
# 检查参数数、输入/输出 shape、causal 前缀、STFT 往返
python run.py audit --device mps --seconds 1
# CPU: python run.py audit --device cpu --seconds 1

# 一次合成数据 backward/Adam step（2.8.0 上 MPS 已验证）
python run.py train-smoke --device mps --seconds 1
```

期望参数数 **2,591,062**；`audit` 会打印 `causal_prefix_max_abs_error: 0.0`。
本机 M1 Pro + torch 2.8.0 上 `audit` / `train-smoke` 已通过；CUDA 机器用 `cuda`。

---

## 4. 训练

GPU（推荐；`bf16` 需要 Ampere 或更新）：

```bash
python train.py \
  --data /path/to/MUSDB18-HQ \
  --run checkpoints/bandscnet \
  --device cuda --precision bf16 \
  --epochs 100 --steps 500 \
  --batch 1 --accum 4 \
  --seconds 11 --layers 4 \
  --workers 2
```

Mac MPS（已验证 1 s 的 audit / train-smoke；11 s 训练会很慢，长训建议 CUDA）：

```bash
export PYTORCH_ENABLE_MPS_FALLBACK=1
python train.py \
  --data /path/to/MUSDB18-HQ \
  --run checkpoints/bandscnet-mps \
  --device mps --precision fp32 \
  --epochs 100 --steps 100 \
  --batch 1 --accum 4 \
  --seconds 11 --layers 4 \
  --workers 0
```

说明：

- 论文用 11 s 片段；`--seconds` 改小只能做 debug，不能直接和论文 SDR 比。
- 默认 Adam 5e-4、500 updates/epoch、梯度裁剪 5、验证 RMSE 选 best、
  50% remix、±6 dB 增益。
- `latest.pt` 可 `--resume` 续训；`best.pt` 按验证 RMSE。
- 监控：`tensorboard --logdir checkpoints/bandscnet/tensorboard`。
- 显存不足：先降 `--seconds` 做 smoke，或换 GPU；MPS 上 11 s 可能很慢/吃内存。
- 这是 reproduction 训练，不是官方训练脚本；先跑 1–2 个 epoch 看 loss 和
  clip SDR proxy 是否正常，再决定是否长训。

---

## 5. 验证与试听

```bash
# 在验证集上跑 museval，先限制 1 首
python evaluate.py evaluate \
  --checkpoint checkpoints/bandscnet/best.pt \
  --data /path/to/MUSDB18-HQ \
  --split val --limit 1 --device cuda

# 写出四轨 WAV 试听
python evaluate.py listen \
  --checkpoint checkpoints/bandscnet/best.pt \
  --data /path/to/MUSDB18-HQ \
  --split val --track "Actions - One Minute Smile" \
  --device cuda
```

验证通过后再跑完整 test split（50 首，museval 较慢）：

```bash
python evaluate.py evaluate \
  --checkpoint checkpoints/bandscnet/best.pt \
  --data /path/to/MUSDB18-HQ \
  --split test --device cuda
```

结果在 `output/evaluation/test-sdr.json`，包括每首、每 stem 的 SDR 中位数。
不要拿训练中的 clip SDR proxy 和论文 museval SDR 直接比。

---

## 6. 导出 ONNX

```bash
python run.py export \
  --checkpoint checkpoints/bandscnet/best.pt \
  --seconds 11 --device cpu \
  --model-dir models

# 用 ONNX Runtime 跑一次 benchmark
python run.py onnx --seconds 11 --device cpu --threads 4 --model-dir models
```

导出的图输入是 **spectrogram** `mix_spec [1,4,T,2049]`，不是 waveform；
STFT/iSTFT 在模型外。T=11 s 固定为 471 帧。这个图是整段 11 s 的因果图，
**不是** stateful streaming 图；真正 92 ms 流式需要在推理侧做分块/重叠或
KV-cache，当前训练框架没有实现。

如果要进 iOS：

1. 需要把 `model.py` 的 STFT/iSTFT 用 vDSP/Accelerate 在 Swift 侧实现，
   或者改成 CoreML 可导出的前端；
2. 4 stem 可以在 App 内合并成 vocals + accompaniment；
3. 先用 ONNX Runtime iOS + CoreML EP 验证，再考虑 CoreML 原生转换；
4. 当前模型没有权重，先训练出可用 checkpoint。

---

## 7. 文件说明

| 文件 | 作用 |
|---|---|
| `model.py` | Band-SCNet causal 模型 + STFT/iSTFT |
| `dataset.py` | MUSDB18-HQ 读取、随机 11 s 片段、remix/gain |
| `train.py` | 训练、验证、checkpoint/resume、TensorBoard |
| `evaluate.py` | 全曲分块、overlap-add、museval、试听 WAV |
| `run.py` | audit / bench / train-smoke / ONNX export |
| `DESIGN.md` | 上游复现的设计假设、参数数、已知限制 |
| `ATTRIBUTION.md` | 上游/论文/改动说明 |
| `LICENSE` | 上游 MIT License |

## 8. 已知限制

- 不是官方实现，结构细节（尤其 separation pairs L、归一化、窗口）是推断的。
- 上游使用矩形窗、`center=False`、`normalized=True`；论文没有完全说明窗口，
  所以和论文 7.79 dB 不保证一致。
- 没有预训练权重；训练成本、数据许可、商用权利都需要自行确认。
- 论文 92 ms 是算法 lookahead；桌面上 RTF 0.478（单线程 i7），手机端未验证。
- 当前 attention 处理整段 11 s，未做 KV-cache；真正实时需要额外工程。
- MUSDB18-HQ 音频只用于研究，不要随 App 或模型仓库分发。

## 9. 本机验证记录

在 M1 Pro / 32 GB / macOS 14.8.5 / PyTorch 2.8.0 上已验证：

| 检查 | 结果 |
|---|---|
| `run.py audit --device mps --seconds 1` | 参数 **2,591,062**；causal prefix error **0.0**；STFT roundtrip **2.4e-7** |
| `run.py train-smoke --device mps --seconds 1` | backward/Adam 成功，全部梯度 finite |
| 模拟 MUSDB 86/14/50 的 `--check-data` | 通过 |
| 1 s 片段 MPS 训练 + validation | 1 update 约 **3.3 s**（随机数据，仅验证流程） |
| 1 s ONNX export | 11.27 MB，max abs error **1.6e-7** |
| 1 s ONNX Runtime CPU 2 threads | RTF **0.162**（1 s 随机输入，不可与论文 11 s 数据直接比） |

**真实 MUSDB18-HQ 训练尚未开始**，因此还没有可比较的 SDR。
MPS 的 1 s smoke 可用，但 11 s 长训在 Mac 上会非常慢（按 1 s 的 3.3 s/step
粗估，500 steps/epoch 会到小时级每 epoch）；正式训练建议 CUDA GPU。

> 注意：`models/` 下只有随机权重导出的 ONNX 时不要当作可用模型；本仓库不包含
> 任何训练好的 checkpoint。
