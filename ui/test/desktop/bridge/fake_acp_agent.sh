#!/bin/bash
# Fake ACP agent used by the bridge tests.
#
# For every JSON-RPC request line received on stdin it answers with a result
# echoing the exact method and params the bridge delivered, so tests can
# assert what the phone bridge forwarded or rewrote.
#
# Usage: fake_acp_agent.sh [--exit-after=N] [--leak=SECRET]
exit_after=0
leak=""
for arg in "$@"; do
  case "$arg" in
    --exit-after=*) exit_after="${arg#--exit-after=}";;
    --leak=*) leak="${arg#--leak=}";;
  esac
done

if [ -n "$leak" ]; then
  # Simulate an agent that prints a secret (e.g. the bridge token) to stderr.
  printf 'token=%s in stderr\n' "$leak" >&2
fi

served=0
while IFS= read -r line; do
  [ -z "$line" ] && continue
  id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9][0-9]*\).*/\1/p')
  method=$(printf '%s' "$line" | sed -n 's/.*"method":"\([^"]*\)".*/\1/p')
  params=$(printf '%s' "$line" | sed -n 's/^.*"params":\(.*\)}$/\1/p')
  served=$((served + 1))
  printf '{"jsonrpc":"2.0","id":%s,"result":{"method":"%s","params":%s,"served":%d}}\n' \
    "${id:-null}" "$method" "${params:-null}" "$served"
  if [ "$exit_after" -gt 0 ] && [ "$served" -ge "$exit_after" ]; then
    exit 7
  fi
done
exit 0
