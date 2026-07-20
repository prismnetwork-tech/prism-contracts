#!/usr/bin/env bash
set -euo pipefail

./scripts/check-repository.sh
forge fmt --check
forge build --build-info --force
forge test -vvv

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
  image=prism-contracts-slither:0.11.3
  docker build --quiet -f deploy/Dockerfile.security -t "$image" . >/dev/null
  docker run --rm \
    -v "$PWD:/workspace:ro" \
    -w /workspace \
    "$image" . \
    --foundry-ignore-compile \
    --foundry-out-directory out \
    --exclude-dependencies \
    --filter-paths 'test|script' \
    --exclude arbitrary-send-eth,reentrancy-events,timestamp,assembly,low-level-calls
fi
