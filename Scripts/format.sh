#!/bin/bash
# Use the same toolchain and configuration for editing and CI.
set -euo pipefail
cd "$(dirname "$0")/.."
paths=(--configuration .swift-format --recursive Package.swift Sources Scripts)
case "${1:-}" in
    "") xcrun swift-format format --in-place "${paths[@]}" ;;
    --check) ;;
    *) echo "Usage: $0 [--check]" >&2; exit 2 ;;
esac
xcrun swift-format lint --strict "${paths[@]}"
