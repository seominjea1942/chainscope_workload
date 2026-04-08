#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

FAKE_BIN="$TMP_DIR/bin"
RESULT_DIR="$TMP_DIR/result"
WORK_DIR="$TMP_DIR/work"
CATALOG_DIR="$WORK_DIR/fixtures/catalog"
SSL_DIR="$WORK_DIR/fixtures/ssl"
mkdir -p "$FAKE_BIN" "$RESULT_DIR" "$CATALOG_DIR"
mkdir -p "$SSL_DIR"

touch "$SSL_DIR/ca.pem"

cat >"$FAKE_BIN/sysbench" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

pwd > "$RESULT_DIR/pwd"
printf '%s\n' "$@" > "$RESULT_DIR/args"
EOF
chmod +x "$FAKE_BIN/sysbench"

cat >"$FAKE_BIN/uname" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf 'Linux\n'
EOF
chmod +x "$FAKE_BIN/uname"

(
  cd "$WORK_DIR"
  PATH="$FAKE_BIN:$PATH" \
  RESULT_DIR="$RESULT_DIR" \
  "$ROOT_DIR/run.sh" seed \
    --mysql-ssl=on \
    --mysql-ssl-ca=fixtures/ssl/ca.pem \
    --catalog-path=fixtures/catalog \
    --schema-only=on \
    >/dev/null
)

grep -q -- "--catalog-path=$CATALOG_DIR" "$RESULT_DIR/args"
grep -q -- "--mysql-ssl-ca=$SSL_DIR/ca.pem" "$RESULT_DIR/args"
test "$(cat "$RESULT_DIR/pwd")" = "$WORK_DIR"
