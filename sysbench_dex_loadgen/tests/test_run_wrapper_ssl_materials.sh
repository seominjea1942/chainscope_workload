#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

FAKE_BIN="$TMP_DIR/bin"
RESULT_DIR="$TMP_DIR/result"
WORK_DIR="$TMP_DIR/work"
SSL_DIR="$WORK_DIR/fixtures/ssl"
mkdir -p "$FAKE_BIN" "$RESULT_DIR" "$SSL_DIR"

touch "$SSL_DIR/ca.pem" "$SSL_DIR/cert.pem" "$SSL_DIR/key.pem"
touch "$WORK_DIR/client-key.pem"

cat >"$FAKE_BIN/sysbench" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

pwd > "$RESULT_DIR/pwd"
printf '%s\n' "$@" > "$RESULT_DIR/args"

test -f client-key.pem
test -f client-cert.pem
test -f cacert.pem
test -s client-key.pem
test -s client-cert.pem
test -s cacert.pem
EOF
chmod +x "$FAKE_BIN/sysbench"

cat >"$FAKE_BIN/uname" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

printf 'Darwin\n'
EOF
chmod +x "$FAKE_BIN/uname"

(
  cd "$WORK_DIR"
  PATH="$FAKE_BIN:$PATH" \
  RESULT_DIR="$RESULT_DIR" \
  "$ROOT_DIR/run.sh" seed \
    --mysql-ssl=on \
    --mysql-ssl-ca=fixtures/ssl/ca.pem \
    --mysql-ssl-cert=fixtures/ssl/cert.pem \
    --mysql-ssl-key=fixtures/ssl/key.pem \
    --mysql-host=example.com \
    --schema-only=on \
    >/dev/null
)

grep -q -- "--mysql-ssl-ca=$SSL_DIR/ca.pem" "$RESULT_DIR/args"
grep -q -- "--mysql-ssl-cert=$SSL_DIR/cert.pem" "$RESULT_DIR/args"
grep -q -- "--mysql-ssl-key=$SSL_DIR/key.pem" "$RESULT_DIR/args"
test "$(cat "$RESULT_DIR/pwd")" != "$WORK_DIR"
test -f "$WORK_DIR/client-key.pem"
grep -q "prepare_full.lua" "$RESULT_DIR/args"
tail -n 1 "$RESULT_DIR/args" | grep -q '^run$'
