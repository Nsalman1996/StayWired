#!/bin/zsh
set -euo pipefail
cd "${0:a:h}/.."
docker build -q -t staywired-test test/linux
docker run --rm --init -v "$PWD:/app:ro" staywired-test bash test/linux/run.sh
