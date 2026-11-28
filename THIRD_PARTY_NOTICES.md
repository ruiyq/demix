# Third-party notices

This repository contains original app/glue code plus the following third-party
components and model references. Model weights are stored via Git LFS in
`App/Resources/Models/`; xcframeworks, datasets and sample audio are **not**
committed and are downloaded locally or generated.

| Component | License | Notes |
|---|---|---|
| [k2-fsa/sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) v2.0.2 | Apache-2.0 | `Vendor/SherpaOnnx` is a trimmed copy with public initializers; see `Vendor/SherpaOnnx/NOTICE`. |
| ONNX Runtime 1.28.2 | MIT | Headers copied to `Packages/DemixCore/Sources/CMDX/ort`; xcframeworks downloaded by `scripts/download_binaries.sh`. |
| UVR MDX-Net 3 (`UVR_MDXNET_3_9662.onnx`) | Check upstream | Weights from TRvlvr/model_repo via UVR; included via Git LFS for this private repo. Verify redistribution rights before making the repository public. |
| HTDemucs CoreML (dexxdean FP16) | MIT | Conversion by dexxdean; original Demucs © Meta, MIT. Included via Git LFS. |
| Spleeter 2stems | MIT | Deezer; included via Git LFS. |
| Band-SCNet reproduction | MIT | `Training/band_scnet` adapted from alhadebe/band-scnet-reproduction (© 2026 Al Hadebe); see `Training/band_scnet/ATTRIBUTION.md` and `LICENSE`. Paper: Yang et al., Interspeech 2025. No trained weights included. |
| MUSDB18-HQ | Research use | Not included. Used only for local Band-SCNet training/evaluation; review the dataset license before any redistribution or commercial use. |
| `qi-feng-le-zh.wav` | Test only | Downloaded from the sherpa-onnx release; do not redistribute with the app. |

The app's original glue code does not carry a separate license file in this
private repository. Add one before making the repository public.
