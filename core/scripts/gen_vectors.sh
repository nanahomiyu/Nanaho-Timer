#!/usr/bin/env bash
# Regenerate (or with --check, verify) core/vectors/{timer,sync,custom,practice}.json from the Rust core.
set -euo pipefail
cd "$(dirname "$0")/.."
for name in timer sync custom practice; do
  if [[ "${1:-}" == "--check" ]]; then
    cargo run --quiet -p gen_vectors -- --check "vectors/$name.json"
  else
    cargo run --quiet -p gen_vectors -- "vectors/$name.json"
    echo "wrote core/vectors/$name.json"
  fi
done
