#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_dir=$(mktemp -d)
port_number=$((19000 + ($$ % 700)))
server_pid=

cleanup() {
  if [ -n "$server_pid" ]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  rm -rf "$test_dir"
}
trap cleanup EXIT INT TERM

cd "$test_dir"
PORT="$port_number" "$repo_dir/build/vacuum-pinning-lab" \
  >"$test_dir/server.log" 2>&1 &
server_pid=$!

attempt=0
until curl --silent --fail "http://127.0.0.1:$port_number/health" \
  | grep --quiet '^ok$'; do
  attempt=$((attempt + 1))
  if [ "$attempt" -ge 40 ]; then
    cat "$test_dir/server.log"
    exit 1
  fi
  sleep 0.2
done

curl --silent --fail "http://127.0.0.1:$port_number/" \
  | grep --quiet 'Vacuum Pinning Lab'
curl --silent --fail "http://127.0.0.1:$port_number/styles.css" \
  | grep --quiet -- '--aubergine:'
curl --silent --fail \
  "http://127.0.0.1:$port_number/api/simulate?write_tps=1800&snapshot_minutes=45&transaction_timeout_minutes=8" \
  | jq --exit-status \
    '.parameters.write_tps == 1800
      and .parameters.snapshot_minutes == 45
      and .strategies[3].longest_snapshot_minutes == 8
      and (.strategies | length) == 4' >/dev/null

curl --silent --dump-header "$test_dir/headers" --output /dev/null \
  "http://127.0.0.1:$port_number/"
grep -i --quiet '^Content-Security-Policy:' "$test_dir/headers"
grep -i --quiet '^X-Content-Type-Options: nosniff' "$test_dir/headers"
grep -i --quiet '^X-Frame-Options: DENY' "$test_dir/headers"

not_found_status=$(curl --silent --output /dev/null --write-out '%{http_code}' \
  "http://127.0.0.1:$port_number/missing")
[ "$not_found_status" = "404" ]

method_headers="$test_dir/method-headers"
method_status=$(curl --silent --request POST --dump-header "$method_headers" \
  --output /dev/null --write-out '%{http_code}' \
  "http://127.0.0.1:$port_number/api/simulate")
[ "$method_status" = "405" ]
grep -i --quiet '^Allow: GET' "$method_headers"

PORT="$port_number" "$repo_dir/build/vacuum-pinning-lab" --healthcheck
echo "HTTP integration checks passed"
