#!/usr/bin/env python3
"""
Optional int8 experiment for the UVR MDX-Net ONNX model.

This is not part of the default pipeline. UVR has not published an INT8
MDX-Net model, and sherpa-onnx keeps the STFT/iSTFT outside the ONNX graph, so
dynamic weight quantization may help only modestly. Benchmark both files with:

    swift run --package-path Packages/DemixCore separation-check \
        Samples/qi-feng-le-zh.wav --model uvr \
        --model-path App/Resources/Models/UVR_MDXNET_3_9662.int8.onnx \
        --chunked

Requires: pip install onnx onnxruntime
"""

from __future__ import annotations

import argparse
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "input",
        nargs="?",
        default="App/Resources/Models/UVR_MDXNET_3_9662.onnx",
    )
    parser.add_argument("--output", default=None)
    parser.add_argument(
        "--weight-type",
        choices=["qint8", "quint8"],
        default="qint8",
    )
    args = parser.parse_args()

    from onnxruntime.quantization import QuantType, quantize_dynamic

    source = Path(args.input)
    if not source.is_file():
        raise SystemExit(f"model not found: {source}")

    target = (
        Path(args.output)
        if args.output
        else source.with_name(source.stem + ".int8.onnx")
    )
    weight_type = QuantType.QInt8 if args.weight_type == "qint8" else QuantType.QUInt8

    print(f"quantizing {source} -> {target} ({args.weight_type})")
    quantize_dynamic(
        model_input=str(source),
        model_output=str(target),
        weight_type=weight_type,
    )

    before = source.stat().st_size
    after = target.stat().st_size
    print(f"size: {before / 1048576:.1f} MB -> {after / 1048576:.1f} MB "
          f"({after / before:.1%})")
    print("Now run separation-check with --model-path", target)


if __name__ == "__main__":
    main()
