#!/bin/bash
# Prepare the locked, architecture-independent packages for our ACP
# adapters. Never run dependency install scripts or touch the user's CLI setup.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"
host="$(cd "$(dirname "$0")/.." && pwd)"
pi="$(cd "$host/../../tools/pi-acp" && pwd)"
cache="$host/build/agent-cache"
mkdir -p "$cache"
bundle="${OMNI_APP_BUNDLE:-${TARGET_BUILD_DIR:-$host/build/macos/Build/Products/Release}/${FULL_PRODUCT_NAME:-OmniBot.app}}"

key="$(cat "$host"/agents/{package.json,package-lock.json} "$pi"/{package.json,package-lock.json,tsconfig.json,LICENSE,src/*.ts} "$0" | shasum -a 256 | cut -c1-24)"
root="$cache/$key"
if [ ! -f "$root/ready" ]; then
  tmp="$(mktemp -d "$cache/stage.XXXXXXXX")"
  trap 'rm -rf "$tmp"' EXIT
  mkdir -p "$tmp/agents/pi" "$tmp/agents/bin"
  if ! command -v node >/dev/null || ! command -v npm >/dev/null ||
     ! node -e 'const [major, minor] = process.versions.node.split(".").map(Number); process.exit(+(major < 22 || (major === 22 && minor < 19)))'; then
    echo 'error: Building the adapters requires Node.js >=22.19 and npm on the build machine.' >&2
    exit 1
  fi
  cp "$host"/agents/{package.json,package-lock.json} "$tmp/agents/"
  cp "$pi"/{package.json,package-lock.json,tsconfig.json,LICENSE} "$tmp/agents/pi/"
  cp -R "$pi/src" "$tmp/agents/pi/"
  (
    cd "$tmp/agents/pi"
    npm ci --ignore-scripts --no-audit --no-fund --prefer-offline --omit=optional
    node node_modules/typescript/bin/tsc
    npm prune --ignore-scripts --no-audit --no-fund --omit=dev --omit=optional --prefer-offline
    rm -rf src
  )
  (
    cd "$tmp/agents"
    npm ci --ignore-scripts --no-audit --no-fund --omit=dev --omit=optional --prefer-offline
    # The ACP client is headless. TUI clipboard/input addons and other
    # platforms' binaries are never loaded by these agents.
    find . -type f \( -name '*.map' -o -name '*.node' -o -name '*.d.ts' -o -name '*.d.mts' -o -name '*.d.cts' \) -delete
    find . -type d -name .bin -prune -exec rm -rf {} +
    node pi/dist/index.js --health
    for name in codex-acp claude-agent-acp omnibot-pi-acp; do
      cat > "bin/$name" <<'LAUNCH'
#!/bin/sh
set -eu
dir="$(cd "$(dirname "$0")/.." && pwd)"
node="${OMNI_AGENT_NODE:-$(command -v node || true)}"
if [ -z "$node" ] || [ ! -x "$node" ]; then
  echo 'Open the app to prepare Node.js, or install Node.js >=22.19.' >&2
  exit 1
fi
case "$(basename "$0")" in
  codex-acp)
    export CODEX_PATH="${CODEX_PATH:-$(command -v codex || true)}"
    entry="$dir/node_modules/@agentclientprotocol/codex-acp/dist/index.js" ;;
  claude-agent-acp)
    export CLAUDE_CODE_EXECUTABLE="${CLAUDE_CODE_EXECUTABLE:-$(command -v claude || true)}"
    entry="$dir/node_modules/@agentclientprotocol/claude-agent-acp/dist/index.js" ;;
  *) entry="$dir/pi/dist/index.js" ;;
esac
export PATH="$(dirname "$node"):$PATH"
exec "$node" "$entry" "$@"
LAUNCH
      chmod 755 "bin/$name"
    done
  )
  mkdir -p "$root"
  mv "$tmp/agents" "$root/"
  touch "$root/ready"
fi
dest="$bundle/Contents/Resources/agents"
# Clean obsolete files in incremental builds.
rm -f "$bundle/Contents/Helpers/node"
mkdir -p "$dest"
if [ ! -f "$dest/build-id" ] || [ "$(cat "$dest/build-id")" != "$key" ]; then
  rsync -a --delete "$root/agents/" "$dest/"
  echo "$key" > "$dest/build-id"
fi
"$dest/bin/omnibot-pi-acp" --health
