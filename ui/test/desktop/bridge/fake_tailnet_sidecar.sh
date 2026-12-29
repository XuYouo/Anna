#!/bin/bash
# Fake omni-tailnet sidecar used by the bridge tests.
#
# Prints the requested NDJSON state lines (30ms apart), then keeps stdin open
# until it is closed or the process is killed, mirroring the real sidecar.
#
# Usage: fake_tailnet_sidecar.sh --events=login,ready,error:Boom
# Without --events it defaults to the login,ready sequence.
events="login,ready"
for arg in "$@"; do
  case "$arg" in
    --events=*) events="${arg#--events=}";;
  esac
done

IFS=',' read -r -a specs <<< "$events"
for spec in "${specs[@]}"; do
  [ -z "$spec" ] && continue
  case "$spec" in
    login)
      printf '{"state":"login","url":"https://login.example.com/tailscale"}\n'
      ;;
    ready)
      printf '{"state":"ready","ip":"100.100.10.10","port":17321}\n'
      ;;
    error*)
      printf '{"state":"error","message":"%s"}\n' "${spec#error:}"
      ;;
  esac
  sleep 0.03
done

# Hold stdin open for the whole lifetime; closing it is the shutdown signal.
while IFS= read -r _; do
  :
done
exit 0
