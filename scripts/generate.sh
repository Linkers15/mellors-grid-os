#!/bin/bash
# Rebuilds everything made from source: store packages, reference docs, and the System folder Xcode needs.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
for job in "store ." "docs ." "image . System"; do swift run --skip-build mlx $job; done
