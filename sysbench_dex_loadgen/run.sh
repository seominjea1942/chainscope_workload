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

ssl_enabled() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --mysql-ssl|--mysql-ssl=on|--mysql-ssl=true|--mysql-ssl=1)
        return 0
        ;;
      --mysql-ssl=off|--mysql-ssl=false|--mysql-ssl=0)
        return 1
        ;;
    esac
  done

  return 1
}

resolve_ca_bundle() {
  local candidate
  for candidate in \
    "${SYSBENCH_SSL_CA_FILE:-}" \
    "${SSL_CERT_FILE:-}" \
    /etc/ssl/cert.pem \
    /opt/homebrew/etc/openssl@3/cert.pem \
    /opt/homebrew/etc/ca-certificates/cert.pem
  do
    if [[ -n "$candidate" && -f "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  return 1
}

absolutize_path() {
  local base_dir="$1"
  local value="$2"

  if [[ -z "$value" || "$value" == /* ]]; then
    printf '%s\n' "$value"
    return 0
  fi

  printf '%s/%s\n' "$base_dir" "$value"
}

normalize_path_args() {
  local base_dir="$1"
  shift

  NORMALIZED_ARGS=()
  local expect_path_flag=""
  local arg
  for arg in "$@"; do
    if [[ -n "$expect_path_flag" ]]; then
      NORMALIZED_ARGS+=("$(absolutize_path "$base_dir" "$arg")")
      expect_path_flag=""
      continue
    fi

    case "$arg" in
      --catalog-path)
        NORMALIZED_ARGS+=("$arg")
        expect_path_flag="--catalog-path"
        ;;
      --mysql-ssl-ca|--mysql-ssl-cert|--mysql-ssl-key)
        NORMALIZED_ARGS+=("$arg")
        expect_path_flag="$arg"
        ;;
      --catalog-path=*)
        NORMALIZED_ARGS+=("--catalog-path=$(absolutize_path "$base_dir" "${arg#--catalog-path=}")")
        ;;
      --mysql-ssl-ca=*)
        NORMALIZED_ARGS+=("--mysql-ssl-ca=$(absolutize_path "$base_dir" "${arg#--mysql-ssl-ca=}")")
        ;;
      --mysql-ssl-cert=*)
        NORMALIZED_ARGS+=("--mysql-ssl-cert=$(absolutize_path "$base_dir" "${arg#--mysql-ssl-cert=}")")
        ;;
      --mysql-ssl-key=*)
        NORMALIZED_ARGS+=("--mysql-ssl-key=$(absolutize_path "$base_dir" "${arg#--mysql-ssl-key=}")")
        ;;
      *)
        NORMALIZED_ARGS+=("$arg")
        ;;
    esac
  done
}

should_stage_ssl_materials() {
  if ! ssl_enabled "$@"; then
    return 1
  fi

  if [[ "$(uname -s 2>/dev/null || true)" != "Darwin" ]]; then
    return 1
  fi

  if [[ -e client-key.pem && -e client-cert.pem && -e cacert.pem ]]; then
    return 1
  fi

  return 0
}

run_sysbench() {
  local script_path="$1"
  shift

  local invocation_cwd="$PWD"
  normalize_path_args "$invocation_cwd" "$@"
  local sysbench_args=("${NORMALIZED_ARGS[@]}")

  if ! should_stage_ssl_materials "${sysbench_args[@]}"; then
    exec sysbench "$script_path" "${sysbench_args[@]}" run
  fi

  local openssl_bin
  openssl_bin="${SYSBENCH_SSL_OPENSSL_BIN:-$(command -v openssl || true)}"
  if [[ -z "$openssl_bin" ]]; then
    echo "OpenSSL is required when --mysql-ssl=on is used with this sysbench build." >&2
    exit 1
  fi

  local ca_bundle
  if ! ca_bundle="$(resolve_ca_bundle)"; then
    echo "Unable to locate a CA bundle for sysbench SSL compatibility." >&2
    exit 1
  fi

  local ssl_tmpdir
  ssl_tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/sysbench-ssl.XXXXXX")"

  "$openssl_bin" req -x509 -newkey rsa:2048 -nodes \
    -keyout "$ssl_tmpdir/client-key.pem" \
    -out "$ssl_tmpdir/client-cert.pem" \
    -subj "/CN=sysbench-local-ssl" \
    -days 1 >/dev/null 2>&1
  cp "$ca_bundle" "$ssl_tmpdir/cacert.pem"

  local status
  if (
    cd "$ssl_tmpdir"
    sysbench "$script_path" "${sysbench_args[@]}" run
  ); then
    status=0
  else
    status=$?
  fi

  rm -rf "$ssl_tmpdir"
  exit "$status"
}

case "${1:-}" in
  seed)
    shift
    run_sysbench "$ROOT_DIR/prepare_full.lua" "$@"
    ;;
  live)
    shift
    live_args=("$@")
    if ! has_flag --events "${live_args[@]}"; then
      live_args=(--events=1000000 "${live_args[@]}")
    fi
    run_sysbench "$ROOT_DIR/run_live.lua" "${live_args[@]}"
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
  - when `--mysql-ssl=on` is present, the wrapper stages temporary SSL files for Homebrew sysbench compatibility
EOF
    ;;
  *)
    echo "Unknown mode: $1" >&2
    echo "Run ./sysbench_dex_loadgen/run.sh --help for usage." >&2
    exit 1
    ;;
esac
