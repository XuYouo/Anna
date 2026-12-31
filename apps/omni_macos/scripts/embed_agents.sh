#!/bin/bash
# Prepare the locked, architecture-independent packages for our ACP
# adapters. Never run dependency install scripts or touch the user's CLI setup.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"
host="$(cd "$(dirname "$0")/.." && pwd)"
pi="$(cd "$host/../../tools/pi-acp" && pwd)"
cache="$host/build/agent-cache"
mkdir -p "$cache"
bundle="${OMNI_APP_BUNDLE:-${TARGET_BUILD_DIR:-$host/build/macos/Build/Products/Release}/${FULL_PRODUCT_NAME:-Anna.app}}"

key="$(cat "$host"/agents/{package.json,package-lock.json,mcp_stdio.go,codex_compaction.mjs,claude_compaction.mjs} "$pi"/{package.json,package-lock.json,tsconfig.json,LICENSE,src/*.ts} "$0" | shasum -a 256 | cut -c1-24)"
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
    # The locked Codex adapter otherwise selects its legacy child protocol
    # whenever model metadata is enabled. Prefer standard ACP child sessions
    # unless the client explicitly requests the legacy extension.
    codex_entry=node_modules/@agentclientprotocol/codex-acp/dist/index.js
    node "$host/agents/codex_compaction.mjs" "$codex_entry"
    node "$host/agents/claude_compaction.mjs" node_modules/@agentclientprotocol/claude-agent-acp/dist
    if [ "$(grep -Fc ' || version2 === 1 && air && standard) return "air";' "$codex_entry")" != 1 ]; then
      echo 'error: Recheck Codex ACP subagent negotiation after the adapter upgrade.' >&2
      exit 1
    fi
    sed -i '' 's/ || version2 === 1 \&\& air \&\& standard) return "air";/) return "air"; if (standard) return "standard";/' "$codex_entry"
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
  # ACP guarantees stdio for MCP. This helper must also work for clients
  # with no Node runtime and no HTTP transport support.
  for arch in arm64 amd64; do
    CGO_ENABLED=0 GOOS=darwin GOARCH="$arch" go build -trimpath -ldflags="-s -w" \
      -o "$tmp/mcp-$arch" "$host/agents/mcp_stdio.go"
  done
  lipo -create "$tmp/mcp-arm64" "$tmp/mcp-amd64" -output "$root/omni-mcp-stdio"
  mv "$tmp/agents" "$root/"
  touch "$root/ready"
fi
dest="$bundle/Contents/Resources/agents"
# Clean obsolete files in incremental builds.
rm -f "$bundle/Contents/Helpers/node"
mkdir -p "$dest" "$bundle/Contents/Helpers"
bridge="$bundle/Contents/Helpers/omni-mcp-stdio"
install -m 755 "$root/omni-mcp-stdio" "$bridge"
identity="${OMNI_CODE_SIGN_IDENTITY:-${EXPANDED_CODE_SIGN_IDENTITY:-${CODE_SIGN_IDENTITY:--}}}"
codesign --force --sign "$identity" --timestamp=none "$bridge"
codesign --verify --strict "$bridge"
if [ ! -f "$dest/build-id" ] || [ "$(cat "$dest/build-id")" != "$key" ]; then
  rsync -a --delete "$root/agents/" "$dest/"
  echo "$key" > "$dest/build-id"
fi
cp "$host/../../docs/third-party/t3code-context-LICENSE.txt" "$dest/"
"$dest/bin/omnibot-pi-acp" --health
