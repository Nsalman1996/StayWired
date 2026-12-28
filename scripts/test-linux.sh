#!/bin/zsh
set -euo pipefail
cd "${0:a:h}/.."
docker build -q -t usb-audio-switch-test test/linux
docker run --rm --init -v "$PWD:/app:ro" usb-audio-switch-test bash test/linux/run.sh
