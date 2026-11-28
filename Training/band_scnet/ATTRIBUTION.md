# Attribution

The Python training code in this directory is adapted from:

- https://github.com/alhadebe/band-scnet-reproduction
- Copyright (c) 2026 Al Hadebe
- MIT License (see LICENSE)

It is an independent reproduction of the architecture described in:

- Junqi Yang, Yuhong Yang, Weiping Tu, Xin Zhao, Cedar Lin,
  "Band-SCNet: A Causal, Lightweight Model for High-Performance Real-Time
  Music Source Separation", Interspeech 2025.
  https://www.isca-archive.org/interspeech_2025/yang25d_interspeech.pdf
  DOI: 10.21437/Interspeech.2025-448

Changes made in this repository:

- vendored under `Training/band_scnet`;
- added Apple `mps` device support to `train.py`, `evaluate.py`, `run.py`;
- made PReLU/linear/attention paths contiguous and replaced PyTorch MPS-unfriendly
  PReLU/Linear calls with equivalent operations, verified on torch 2.8.0;
- changed local default paths for checkpoints/outputs;
- added `requirements.txt`, `setup.sh`, and this training README.

No pretrained weights, no MUSDB18-HQ audio, and no official Band-SCNet code
are included. The upstream reproduction explicitly notes that its architecture
contains inferred design choices and that no real-data SDR has been validated.
