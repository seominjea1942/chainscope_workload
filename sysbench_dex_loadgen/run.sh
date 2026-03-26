#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

has_flag() {
  local prefix="$1"
  shift

  local arg
  for arg in "$@"; do
    if [[ "$arg" == "$prefix" || "$arg" == "$prefix="* ]]; then
      return 0
    fi
  done

  return 1
}

case "${1:-}" in
  seed)
    shift
    exec sysbench "$ROOT_DIR/prepare_full.lua" "$@" run
    ;;
  live)
    shift
    live_args=("$@")
    if ! has_flag --events "${live_args[@]}"; then
      live_args=(--events=1000000 "${live_args[@]}")
    fi
    exec sysbench "$ROOT_DIR/run_live.lua" "${live_args[@]}" run
    ;;
  ""|-h|--help|help)
    cat <<'EOF'
Usage:
  ./sysbench_dex_loadgen/run.sh seed [sysbench args]
  ./sysbench_dex_loadgen/run.sh live [sysbench args]

Notes:
  - `seed` wraps prepare_full.lua
  - `live` wraps run_live.lua
  - `live` injects --events=1000000 when you do not pass --events
EOF
    ;;
  *)
    echo "Unknown mode: $1" >&2
    echo "Run ./sysbench_dex_loadgen/run.sh --help for usage." >&2
    exit 1
    ;;
esac
