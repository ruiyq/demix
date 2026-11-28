# Third-party notices

This repository contains original app/glue code plus the following third-party
components and model references. Model weights, xcframeworks, datasets and
sample audio are **not** committed; they are downloaded locally or generated.

| Component | License | Notes |
|---|---|---|
| [k2-fsa/sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) v2.0.2 | Apache-2.0 | `Vendor/SherpaOnnx` is a trimmed copy with public initializers; see `Vendor/SherpaOnnx/NOTICE`. |
| ONNX Runtime 1.28.2 | MIT | Headers copied to `Packages/DemixCore/Sources/CMDX/ort`; xcframeworks downloaded by `scripts/download_binaries.sh`. |
| UVR MDX-Net 3 (`UVR_MDXNET_3_9662.onnx`) | Check upstream | Weights from TRvlvr/model_repo via UVR; downloaded by `scripts/download_models.sh`. Verify redistribution rights before publishing weights. |
| HTDemucs CoreML (dexxdean FP16) | MIT | Conversion by dexxdean; original Demucs © Meta, MIT. Downloaded by `scripts/download_htdemucs.sh`. |
| Spleeter 2stems | MIT | Deezer; downloaded by `scripts/download_models.sh`. |
| Band-SCNet reproduction | MIT | `Training/band_scnet` adapted from alhadebe/band-scnet-reproduction (© 2026 Al Hadebe); see `Training/band_scnet/ATTRIBUTION.md` and `LICENSE`. Paper: Yang et al., Interspeech 2025. No trained weights included. |
| MUSDB18-HQ | Research use | Not included. Used only for local Band-SCNet training/evaluation; review the dataset license before any redistribution or commercial use. |
| `qi-feng-le-zh.wav` | Test only | Downloaded from the sherpa-onnx release; do not redistribute with the app. |

The app's original glue code does not carry a separate license file in this
private repository. Add one before making the repository public.
