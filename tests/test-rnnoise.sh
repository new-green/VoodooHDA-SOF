#!/bin/bash
# The faster matrix loops in tranc/rnnoise/rnn.c against the stock RNNoise v0.1.1 loops, bit for bit,
# with the real model; then the kernel wrapper (residual noise, jumps). Needs a C compiler; runs on
# Linux and macOS.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
RNN="$HERE/../tranc/rnnoise"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
CC="${CC:-$(command -v cc || command -v clang || command -v gcc)}"
[ -n "$CC" ] || { echo "no C compiler"; exit 1; }
# optimized like the kext; no fused multiply-add, which the kext (SSE4) does not have either
FLAGS=(-std=gnu11 -O3 -ffp-contract=off -fno-math-errno -w -I"$RNN")
"$CC" "${FLAGS[@]}" "$HERE/rnnoise/test_rnn.c" "$RNN/rnn_data.c" -o "$T/rnn"
"$CC" "${FLAGS[@]}" "$HERE/rnnoise/test_denoise.c" "$RNN"/{denoise,rnn,rnn_data,pitch,celt_lpc,kiss_fft}.c -o "$T/denoise"
"$T/rnn"
"$T/denoise"
