#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -U pip
# For CUDA, install the matching torch wheel before this script's pip install;
# requirements.txt will then see torch as satisfied.
python -m pip install -r requirements.txt
echo "Activate with: source $(pwd)/.venv/bin/activate"
