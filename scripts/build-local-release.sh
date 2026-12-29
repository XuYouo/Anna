#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

NDK_VERSION="${NDK_VERSION:-28.2.13676358}"
FLUTTER_DIR="$ROOT_DIR/ui"
ARTIFACT_DIR="$ROOT_DIR/app/build/outputs/release-artifacts"

INSTALL_APK=0
SKIP_FLUTTER=0
SKIP_BUILD=0
NON_INTERACTIVE=0
EDITION="standard"
REF_NAME=""
SAFE_REF_NAME=""
OUT_DIR=""
PUBLISH_GITHUB=0
GITHUB_REPO="${GITHUB_REPOSITORY:-}"
GITHUB_TARGET=""
RELEASE_TRACK=""
RELEASE_DRAFT=""
RELEASE_PRERELEASE=""

usage() {
  cat <<'EOF'
Usage:
  bash scripts/build-local-release.sh [options]

Options:
  --edition standard  Build the Android release APK. Defaults to standard.
  --install           Build one release APK and install it with adb.
  --bundle            Unsupported; APK only for now.
  --skip-flutter      Skip `flutter pub get` in ui/.
  --skip-build        Reuse a staged APK and its matching webchat.zip.
  --tag TAG           Release tag/ref used in output file names.
                      Defaults to the exact git tag, or v<app versionName>.
  --ref-name NAME     Alias for --tag.
  --out-dir DIR       Defaults to app/build/outputs/release-artifacts/manual/<tag>.
  --publish-github    Create/update a GitHub release and upload the APK and WebUI.
  --github-repo OWNER/REPO
                      Defaults to GITHUB_REPOSITORY or the origin GitHub remote.
  --github-target COMMIT
                      Target commitish when creating a new GitHub release.
                      Defaults to HEAD.
  --non-interactive   Do not prompt for missing signing values.
  --help              Show this help text.

Required signing values (environment, ~/.gradle/gradle.properties, or prompt):
  ANNA_RELEASE_STORE_PWD
  ANNA_RELEASE_KEY_ALIAS

Optional environment variables:
  ANNA_RELEASE_STORE_FILE   Defaults to ./anna-release.jks when present.
  ANNA_RELEASE_KEY_PWD      Defaults to ANNA_RELEASE_STORE_PWD.
  ANNA_RELEASE_*            May also be set in ~/.gradle/gradle.properties.
  ANDROID_SDK_ROOT          Auto-detected from local.properties when absent.
  ANDROID_NDK_HOME          Auto-detected as $ANDROID_SDK_ROOT/ndk/28.2.13676358 when absent.
  GRADLE_OPTS              Defaults to the same memory settings used in CI.

Publishing credentials are read from environment variables only, to avoid
leaking tokens through shell history or process listings:
  GH_TOKEN or GITHUB_TOKEN
EOF
}

read_gradle_property() {
  local property_name="$1"
  local property_file="$2"

  [[ -f "$property_file" ]] || return 1

  awk -v key="$property_name" '
    /^[[:space:]]*(#|$)/ { next }
    {
      line = $0
      sub(/^[[:space:]]*/, "", line)
      if (index(line, key "=") == 1) {
        sub(/^[^=]*=/, "", line)
        value = line
      }
    }
    END {
      if (value != "") {
        print value
        exit 0
      }
      exit 1
    }
  ' "$property_file"
}

load_gradle_property_if_empty() {
  local property_name="$1"
  local property_value=""
  local property_file=""

  if [[ -n "${!property_name:-}" ]]; then
    return
  fi

  for property_file in "${HOME:-}/.gradle/gradle.properties" "$ROOT_DIR/gradle.properties"; do
    property_value="$(read_gradle_property "$property_name" "$property_file" 2>/dev/null || true)"
    if [[ -n "$property_value" ]]; then
      export "$property_name=$property_value"
      return
    fi
  done
}

prompt_if_empty() {
  local property_name="$1"
  local prompt_text="$2"
  local silent="${3:-0}"
  local property_value=""

  if [[ -n "${!property_name:-}" || "$NON_INTERACTIVE" -eq 1 || ! -t 0 ]]; then
    return
  fi

  if [[ "$silent" -eq 1 ]]; then
    read -r -s -p "$prompt_text: " property_value
    printf '\n'
  else
    read -r -p "$prompt_text: " property_value
  fi

  if [[ -n "$property_value" ]]; then
    export "$property_name=$property_value"
  fi
}

write_sha256() {
  local file_path="$1"
  local checksum_path="${file_path}.sha256"
  local dir_name
  local base_name
  dir_name="$(dirname "$file_path")"
  base_name="$(basename "$file_path")"

  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$dir_name" && sha256sum "$base_name") > "$checksum_path"
  elif command -v shasum >/dev/null 2>&1; then
    (cd "$dir_name" && shasum -a 256 "$base_name") > "$checksum_path"
  elif command -v openssl >/dev/null 2>&1; then
    local digest
    digest="$(openssl dgst -sha256 -r "$file_path" | awk '{print $1}')"
    printf '%s  %s\n' "$digest" "$base_name" > "$checksum_path"
  else
    echo "Missing checksum tool. Install sha256sum, shasum, or openssl." >&2
    exit 1
  fi

  cat "$checksum_path"
}

sha256_of() {
  local file_path="$1"

  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file_path" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file_path" | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 -r "$file_path" | awk '{print $1}'
  else
    echo "Missing checksum tool. Install sha256sum, shasum, or openssl." >&2
    exit 1
  fi
}

safe_ref_name() {
  printf '%s' "$1" | sed 's#[^A-Za-z0-9._-]#-#g'
}

default_ref_name() {
  local exact_tag=""
  local version_name=""

  exact_tag="$(git describe --tags --exact-match 2>/dev/null || true)"
  if [[ -n "$exact_tag" ]]; then
    printf '%s\n' "$exact_tag"
    return
  fi

  version_name="$(sed -n 's/^[[:space:]]*versionName[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' app/build.gradle.kts | head -n 1)"
  if [[ -n "$version_name" ]]; then
    printf 'v%s\n' "$version_name"
    return
  fi

  date -u '+local-%Y%m%d-%H%M%S'
}

require_command() {
  local command_name="$1"
  if ! command -v "$command_name" >/dev/null 2>&1; then
    echo "Missing required command: $command_name" >&2
    exit 1
  fi
}

python_bin() {
  if command -v python3.11 >/dev/null 2>&1; then
    printf '%s\n' python3.11
  else
    printf '%s\n' python3
  fi
}

# Check the descriptor and all shared images in the actual APK. A previous
# release may be staged in OUT_DIR while the checkout has a newer web build.
verify_webchat_pair() {
  "$WEBCHAT_PYTHON" - "$1" "$2" "$REF_NAME" "$WEBCHAT_REPO" <<'PY'
import hashlib
import json
import sys
from pathlib import Path
from urllib.parse import quote
from zipfile import ZipFile

apk, archive, tag, repo = sys.argv[1:]
github = f"https://github.com/{repo}/releases/download/{quote(tag, safe='')}/webchat.zip"
if not Path(apk).is_file() or not Path(archive).is_file():
    raise SystemExit(f"Expected the staged APK and webchat.zip together: {apk}, {archive}")
with ZipFile(apk) as app:
    if "assets/webchat-bundle.json" not in app.namelist():
        raise SystemExit("APK has no WebUI descriptor. Rebuild without --skip-build.")
    data = json.loads(app.read("assets/webchat-bundle.json"))
    if (set(data) != {"tag", "githubUrl", "size", "sha256"} or
            data.get("tag") != tag or data.get("githubUrl") != github or
            data.get("size") != Path(archive).stat().st_size or
            data.get("sha256") != hashlib.sha256(Path(archive).read_bytes()).hexdigest()):
        raise SystemExit("WebUI tag, source, size or digest does not match the APK. Rebuild without --skip-build.")
    with ZipFile(archive) as web:
        for name, digest in json.loads(web.read("shared-assets.json")).items():
            apk_name = "assets/flutter_assets/" + name[len("assets/"):]
            if not name.startswith("assets/assets/") or hashlib.sha256(app.read(apk_name)).hexdigest() != digest:
                raise SystemExit(f"Shared WebUI asset does not match the APK: {name}")
PY
}

detect_github_repo() {
  local remote_url=""

  if [[ -n "$GITHUB_REPO" ]]; then
    printf '%s\n' "$GITHUB_REPO"
    return
  fi

  remote_url="$(git remote get-url origin 2>/dev/null || true)"
  case "$remote_url" in
    git@github.com:*.git)
      remote_url="${remote_url#git@github.com:}"
      remote_url="${remote_url%.git}"
      ;;
    https://github.com/*.git)
      remote_url="${remote_url#https://github.com/}"
      remote_url="${remote_url%.git}"
      ;;
    https://github.com/*)
      remote_url="${remote_url#https://github.com/}"
      ;;
    *)
      remote_url=""
      ;;
  esac

  if [[ -z "$remote_url" ]]; then
    echo "Unable to detect GitHub repo. Pass --github-repo OWNER/REPO." >&2
    exit 1
  fi

  printf '%s\n' "$remote_url"
}

determine_release_mode() {
  local normalized_ref="${REF_NAME#v}"

  if [[ "$normalized_ref" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    RELEASE_TRACK="beta"
    RELEASE_DRAFT="false"
    RELEASE_PRERELEASE="true"
  elif [[ "$normalized_ref" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    RELEASE_TRACK="stable"
    RELEASE_DRAFT="false"
    RELEASE_PRERELEASE="false"
  else
    RELEASE_TRACK="custom"
    RELEASE_DRAFT="true"
    RELEASE_PRERELEASE="false"
  fi
}

staged_release_files() {
  local edition=""

  for edition in "${EDITIONS[@]}"; do
    printf '%s\n' "$OUT_DIR/OpenOmniBot-${SAFE_REF_NAME}-${edition}.apk"
    printf '%s\n' "$OUT_DIR/OpenOmniBot-${SAFE_REF_NAME}-${edition}.apk.sha256"
  done
  printf '%s\n' "$OUT_DIR/webchat.zip" "$OUT_DIR/webchat.zip.sha256"
}

publish_github_release() {
  local repo="$1"
  local target="$2"
  local files=()
  local gh_args=()
  local file_path=""

  require_command gh

  if [[ -n "${GITHUB_TOKEN:-}" && -z "${GH_TOKEN:-}" ]]; then
    export GH_TOKEN="$GITHUB_TOKEN"
  fi

  if [[ -z "${GH_TOKEN:-}" ]]; then
    gh auth status --hostname github.com >/dev/null
  fi

  while IFS= read -r file_path; do
    files+=("$file_path")
  done < <(staged_release_files)

  if gh release view "$REF_NAME" --repo "$repo" >/dev/null 2>&1; then
    echo "GitHub release exists; uploading assets with --clobber..."
    gh release upload "$REF_NAME" "${files[@]}" --repo "$repo" --clobber
    return
  fi

  gh_args=(release create "$REF_NAME" "${files[@]}" --repo "$repo" --target "$target" --generate-notes)
  if [[ "$RELEASE_DRAFT" == "true" ]]; then
    gh_args+=(--draft)
  fi
  if [[ "$RELEASE_PRERELEASE" == "true" ]]; then
    gh_args+=(--prerelease)
  fi

  echo "Creating GitHub release $REF_NAME in $repo..."
  gh "${gh_args[@]}"
}

preflight_publish_settings() {
  if [[ "$PUBLISH_GITHUB" -eq 1 ]]; then
    require_command gh
    if [[ -n "${GITHUB_TOKEN:-}" && -z "${GH_TOKEN:-}" ]]; then
      export GH_TOKEN="$GITHUB_TOKEN"
    fi
    if ! gh auth status --hostname github.com >/dev/null 2>&1; then
      echo "GitHub publishing requires gh login or GH_TOKEN/GITHUB_TOKEN." >&2
      exit 1
    fi
  fi
}

task_for_edition() {
  case "$1" in
    standard)
      printf '%s\n' assembleProductionStandardRelease
      ;;
    *)
      echo "Invalid edition: $1" >&2
      exit 1
      ;;
  esac
}

flutter_target_for_edition() {
  case "$1" in
    standard)
      printf '%s\n' lib/main_standard.dart
      ;;
    *)
      echo "Invalid edition: $1" >&2
      exit 1
      ;;
  esac
}

apk_path_for_edition() {
  case "$1" in
    standard)
      printf '%s\n' "$ROOT_DIR/app/build/outputs/apk/productionStandard/release/app-production-standard-release.apk"
      ;;
    *)
      echo "Invalid edition: $1" >&2
      exit 1
      ;;
  esac
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --edition)
      if [[ $# -lt 2 ]]; then
        echo "--edition requires the value: standard" >&2
        exit 1
      fi
      EDITION="$2"
      shift
      ;;
    --edition=*)
      EDITION="${1#--edition=}"
      ;;
    --install)
      INSTALL_APK=1
      ;;
    --bundle)
      echo "AAB builds are unsupported; build the APK instead." >&2
      exit 1
      ;;
    --skip-flutter)
      SKIP_FLUTTER=1
      ;;
    --skip-build)
      SKIP_BUILD=1
      ;;
    --tag|--ref-name)
      if [[ $# -lt 2 ]]; then
        echo "$1 requires a value" >&2
        exit 1
      fi
      REF_NAME="$2"
      shift
      ;;
    --tag=*|--ref-name=*)
      REF_NAME="${1#*=}"
      ;;
    --out-dir)
      if [[ $# -lt 2 ]]; then
        echo "--out-dir requires a value" >&2
        exit 1
      fi
      OUT_DIR="$2"
      shift
      ;;
    --out-dir=*)
      OUT_DIR="${1#--out-dir=}"
      ;;
    --publish-github)
      PUBLISH_GITHUB=1
      ;;
    --github-repo)
      if [[ $# -lt 2 ]]; then
        echo "--github-repo requires a value" >&2
        exit 1
      fi
      GITHUB_REPO="$2"
      shift
      ;;
    --github-repo=*)
      GITHUB_REPO="${1#--github-repo=}"
      ;;
    --github-target)
      if [[ $# -lt 2 ]]; then
        echo "--github-target requires a value" >&2
        exit 1
      fi
      GITHUB_TARGET="$2"
      shift
      ;;
    --github-target=*)
      GITHUB_TARGET="${1#--github-target=}"
      ;;
    --non-interactive)
      NON_INTERACTIVE=1
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
  shift
done

case "$EDITION" in
  standard)
    EDITIONS=(standard)
    ;;
  *)
    echo "Invalid edition: $EDITION" >&2
    usage
    exit 1
    ;;
esac

if [[ -z "$REF_NAME" ]]; then
  REF_NAME="$(default_ref_name)"
fi

SAFE_REF_NAME="$(safe_ref_name "$REF_NAME")"
if [[ -z "$SAFE_REF_NAME" ]]; then
  echo "Unable to derive a non-empty safe ref name from: $REF_NAME" >&2
  exit 1
fi

if [[ "$PUBLISH_GITHUB" -eq 1 ]]; then
  if [[ "$REF_NAME" =~ [[:space:]] ]]; then
    echo "Release tag/ref must not contain whitespace when publishing: $REF_NAME" >&2
    exit 1
  fi
fi

if [[ -z "$OUT_DIR" ]]; then
  OUT_DIR="$ARTIFACT_DIR/manual/$SAFE_REF_NAME"
elif [[ "$OUT_DIR" != /* ]]; then
  OUT_DIR="$ROOT_DIR/$OUT_DIR"
fi

determine_release_mode
if [[ "$PUBLISH_GITHUB" -eq 1 ]]; then
  GITHUB_REPO="$(detect_github_repo)"
fi
if [[ "$PUBLISH_GITHUB" -eq 1 && -z "$GITHUB_TARGET" ]]; then
  GITHUB_TARGET="$(git rev-parse HEAD)"
fi
preflight_publish_settings
WEBCHAT_PYTHON="$(python_bin)"
require_command "$WEBCHAT_PYTHON"
WEBCHAT_REPO="${GITHUB_REPO:-XuYouo/Anna}"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
load_gradle_property_if_empty ANNA_RELEASE_STORE_FILE
load_gradle_property_if_empty ANNA_RELEASE_STORE_PWD
load_gradle_property_if_empty ANNA_RELEASE_KEY_ALIAS
load_gradle_property_if_empty ANNA_RELEASE_KEY_PWD

if [[ -z "${ANNA_RELEASE_STORE_FILE:-}" && -f "$ROOT_DIR/anna-release.jks" ]]; then
  export ANNA_RELEASE_STORE_FILE="$ROOT_DIR/anna-release.jks"
fi

if [[ -n "${ANNA_RELEASE_STORE_FILE:-}" ]]; then
  case "$ANNA_RELEASE_STORE_FILE" in
    "~/"*) export ANNA_RELEASE_STORE_FILE="${HOME}/${ANNA_RELEASE_STORE_FILE#~/}" ;;
    /*) ;;
    *) export ANNA_RELEASE_STORE_FILE="$ROOT_DIR/$ANNA_RELEASE_STORE_FILE" ;;
  esac
fi

prompt_if_empty ANNA_RELEASE_STORE_PWD "Release keystore password" 1
prompt_if_empty ANNA_RELEASE_KEY_ALIAS "Release key alias" 0

if [[ -z "${ANNA_RELEASE_STORE_PWD:-}" ]]; then
  echo "Missing ANNA_RELEASE_STORE_PWD" >&2
  echo "Set it in the environment, ~/.gradle/gradle.properties, or rerun without --non-interactive to enter it." >&2
  exit 1
fi

if [[ -z "${ANNA_RELEASE_KEY_ALIAS:-}" ]]; then
  echo "Missing ANNA_RELEASE_KEY_ALIAS" >&2
  echo "Set it in the environment, ~/.gradle/gradle.properties, or rerun without --non-interactive to enter it." >&2
  exit 1
fi

if [[ -z "${ANNA_RELEASE_STORE_FILE:-}" ]]; then
  echo "Missing ANNA_RELEASE_STORE_FILE and default ./anna-release.jks was not found" >&2
  exit 1
fi

if [[ ! -f "$ANNA_RELEASE_STORE_FILE" ]]; then
  echo "Keystore not found: $ANNA_RELEASE_STORE_FILE" >&2
  exit 1
fi

if [[ -z "${ANNA_RELEASE_KEY_PWD:-}" ]]; then
  export ANNA_RELEASE_KEY_PWD="$ANNA_RELEASE_STORE_PWD"
fi

export ORG_GRADLE_PROJECT_ANNA_RELEASE_STORE_FILE="$ANNA_RELEASE_STORE_FILE"
export ORG_GRADLE_PROJECT_ANNA_RELEASE_STORE_PWD="$ANNA_RELEASE_STORE_PWD"
export ORG_GRADLE_PROJECT_ANNA_RELEASE_KEY_ALIAS="$ANNA_RELEASE_KEY_ALIAS"
export ORG_GRADLE_PROJECT_ANNA_RELEASE_KEY_PWD="$ANNA_RELEASE_KEY_PWD"

if [[ -z "${ANDROID_SDK_ROOT:-}" && -f "$ROOT_DIR/local.properties" ]]; then
  sdk_dir="$(sed -n 's/^sdk\.dir=//p' "$ROOT_DIR/local.properties" | tail -n 1)"
  if [[ -n "$sdk_dir" ]]; then
    sdk_dir="${sdk_dir//\\:/:}"
    sdk_dir="${sdk_dir//\\\\/\\}"
    export ANDROID_SDK_ROOT="$sdk_dir"
  fi
fi

if [[ -z "${ANDROID_SDK_ROOT:-}" && -n "${ANDROID_HOME:-}" ]]; then
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
fi

if [[ -z "${ANDROID_SDK_ROOT:-}" ]]; then
  echo "Missing ANDROID_SDK_ROOT and could not detect it from local.properties" >&2
  exit 1
fi

if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  export ANDROID_NDK_HOME="$ANDROID_SDK_ROOT/ndk/$NDK_VERSION"
fi

if [[ -z "${ANDROID_NDK_ROOT:-}" ]]; then
  export ANDROID_NDK_ROOT="$ANDROID_NDK_HOME"
fi

if [[ ! -d "$ANDROID_NDK_HOME" ]]; then
  cat >&2 <<EOF
Android NDK not found: $ANDROID_NDK_HOME
Install the CI-matching NDK with:
  sdkmanager "ndk;$NDK_VERSION"
EOF
  exit 1
fi

if [[ -z "${GRADLE_OPTS:-}" ]]; then
  export GRADLE_OPTS="-Dorg.gradle.jvmargs=-Xmx5g -XX:MaxMetaspaceSize=1g -Dfile.encoding=UTF-8 --enable-native-access=ALL-UNNAMED"
fi

cpu_count="$(getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
if [[ "$cpu_count" -ge 4 ]]; then
  max_workers=4
elif [[ "$cpu_count" -ge 2 ]]; then
  max_workers="$cpu_count"
else
  max_workers=2
fi

echo "Repo root: $ROOT_DIR"
echo "Edition(s): ${EDITIONS[*]}"
echo "Release ref: $REF_NAME"
echo "Release track: $RELEASE_TRACK"
echo "Staging dir: $OUT_DIR"
echo "Keystore: $ANNA_RELEASE_STORE_FILE"
echo "Android SDK: $ANDROID_SDK_ROOT"
echo "Android NDK: $ANDROID_NDK_HOME"
echo "Gradle max workers: $max_workers"

chmod +x ./gradlew
mkdir -p "$ARTIFACT_DIR"

if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
  echo "Installing Flutter dependencies..."
  (cd "$FLUTTER_DIR" && flutter pub get --enforce-lockfile)
fi

require_command pnpm
require_command zip
echo "Building the downloadable Flutter WebUI before Android assets are merged..."
WEBCHAT_RELEASE_TAG="$REF_NAME" GITHUB_REPOSITORY="$WEBCHAT_REPO" \
  pnpm --dir "$ROOT_DIR/webchat" run build

for edition in "${EDITIONS[@]}"; do
  task="$(task_for_edition "$edition")"
  flutter_target="$(flutter_target_for_edition "$edition")"
  source_apk="$(apk_path_for_edition "$edition")"
  artifact_apk="$ARTIFACT_DIR/OpenOmniBot-${edition}.apk"

  echo "Building $edition release APK with $flutter_target..."
  ./gradlew \
    --no-daemon \
    --build-cache \
    --max-workers="$max_workers" \
    "$task" \
    -POOB_WEBCHAT_PREBUILT=true \
    -Ptarget="$flutter_target"

  if [[ ! -f "$source_apk" ]]; then
    echo "Build finished but APK was not found: $source_apk" >&2
    exit 1
  fi

  verify_webchat_pair "$source_apk" "$ROOT_DIR/webchat/bundle/webchat.zip"
  cp "$ROOT_DIR/webchat/bundle/webchat.zip" "$ARTIFACT_DIR/webchat.zip"
  cp "$source_apk" "$artifact_apk"
  echo "APK ready: $artifact_apk"
  write_sha256 "$artifact_apk"

  if [[ "$INSTALL_APK" -eq 1 ]]; then
    echo "Installing $edition APK via adb..."
    adb install -r "$artifact_apk"
  fi
done
else
  echo "Release ref: $REF_NAME"
  echo "Release track: $RELEASE_TRACK"
  echo "Staging dir: $OUT_DIR"
  echo "Skipping APK and WebUI builds. Checking the staged pair."
fi

mkdir -p "$OUT_DIR"

for edition in "${EDITIONS[@]}"; do
  source_apk="$ARTIFACT_DIR/OpenOmniBot-${edition}.apk"
  target_apk="$OUT_DIR/OpenOmniBot-${SAFE_REF_NAME}-${edition}.apk"

  if [[ "$SKIP_BUILD" -eq 1 && -f "$target_apk" ]]; then
    source_apk="$target_apk"
  fi
  source_webchat="$(dirname "$source_apk")/webchat.zip"
  if [[ "$SKIP_BUILD" -eq 1 ]]; then
    verify_webchat_pair "$source_apk" "$source_webchat"
  fi
  if [[ ! "$source_apk" -ef "$target_apk" ]]; then
    cp "$source_apk" "$target_apk"
  fi
done

if [[ ! "$source_webchat" -ef "$OUT_DIR/webchat.zip" ]]; then
  cp "$source_webchat" "$OUT_DIR/webchat.zip"
fi

{
  printf 'ref_name=%s\n' "$REF_NAME"
  printf 'safe_ref_name=%s\n' "$SAFE_REF_NAME"
  printf 'commit=%s\n' "$(git rev-parse HEAD 2>/dev/null || printf unknown)"
  printf 'built_at_utc=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  while IFS= read -r asset; do
    [[ "$asset" == *.sha256 ]] && continue
    write_sha256 "$asset" >/dev/null
    sha256="$(awk '{print $1}' "${asset}.sha256")"
    size_bytes="$(wc -c < "$asset" | tr -d ' ')"
    printf 'asset=%s sha256=%s size=%s\n' "$(basename "$asset")" "$sha256" "$size_bytes"
  done < <(staged_release_files)
} > "$OUT_DIR/manifest.txt"

printf '\nManual upload artifacts are ready in:\n  %s\n\n' "$OUT_DIR"
find "$OUT_DIR" -maxdepth 1 -type f \( -name '*.apk' -o -name 'webchat.zip' -o -name '*.sha256' -o -name 'manifest.txt' \) -print | sort | sed 's#^#  #'

if [[ "$PUBLISH_GITHUB" -eq 1 ]]; then
  publish_github_release "$GITHUB_REPO" "$GITHUB_TARGET"
fi
