#!/usr/bin/env bash
set -euo pipefail

dry_run=false
workdir=""
log_dir=""
shards_csv=""

usage() {
  cat <<'EOF'
Usage:
  run_shard_bundle.sh [--dry-run] --workdir=/path --log-dir=/path --shards=0,8,16 -- <base command>

Behavior:
  - creates one `run-shard-<id>.sh` launcher per shard under `--workdir`
  - appends `--shard-id=<id>` to the base command
  - starts each launcher with `nohup`
  - with `--dry-run`, prints the generated script bodies and start commands instead

Notes:
  - pass the shard-common command after `--`
  - the base command must not already contain `--shard-id`
EOF
}

while (($# > 0)); do
  case "$1" in
    --dry-run)
      dry_run=true
      shift
      ;;
    --workdir=*)
      workdir="${1#*=}"
      shift
      ;;
    --log-dir=*)
      log_dir="${1#*=}"
      shift
      ;;
    --shards=*)
      shards_csv="${1#*=}"
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "$workdir" || -z "$log_dir" || -z "$shards_csv" || $# -eq 0 ]]; then
  usage >&2
  exit 1
fi

base_cmd=("$@")
for arg in "${base_cmd[@]}"; do
  if [[ "$arg" == "--shard-id" || "$arg" == --shard-id=* ]]; then
    echo "base command must not already include --shard-id" >&2
    exit 1
  fi
done

IFS=',' read -r -a raw_shards <<<"$shards_csv"
declare -a shards=()
for shard in "${raw_shards[@]}"; do
  shard="${shard//[[:space:]]/}"
  [[ -z "$shard" ]] && continue
  if [[ ! "$shard" =~ ^[0-9]+$ ]]; then
    echo "invalid shard id: $shard" >&2
    exit 1
  fi
  shards+=("$shard")
done

if ((${#shards[@]} == 0)); then
  echo "no shard ids provided" >&2
  exit 1
fi

if [[ "$dry_run" != true ]]; then
  mkdir -p "$workdir" "$log_dir"
fi

shell_escape_args() {
  local out=()
  local arg
  for arg in "$@"; do
    printf -v arg '%q' "$arg"
    out+=("$arg")
  done
  printf '%s' "${out[*]}"
}

for shard in "${shards[@]}"; do
  launcher="$workdir/run-shard-$shard.sh"
  logfile="$log_dir/shard-$shard.log"
  full_cmd=("${base_cmd[@]}" "--shard-id=$shard")
  escaped_cmd="$(shell_escape_args "${full_cmd[@]}")"

  if [[ "$dry_run" == true ]]; then
    cat <<EOF
cat > $launcher <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
cd $workdir
exec $escaped_cmd > $logfile 2>&1
EOS
chmod +x $launcher
nohup bash $launcher >/dev/null 2>&1 < /dev/null &
EOF
    continue
  fi

  cat >"$launcher" <<EOF
#!/usr/bin/env bash
set -euo pipefail
cd $workdir
exec $escaped_cmd > $logfile 2>&1
EOF
  chmod +x "$launcher"
  nohup bash "$launcher" >/dev/null 2>&1 < /dev/null &
done
