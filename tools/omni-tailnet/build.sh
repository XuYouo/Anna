#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

readonly TAGS="ts_omit_logtail,ts_omit_acme,ts_omit_webclient"
readonly ANDROID_API="29"
readonly BIN_NAME="libomni_tailnet.so"

usage() {
  echo "Usage:" >&2
  echo "  build.sh macos <absolute output file path>" >&2
  echo "  build.sh android <absolute output jniLibs dir path>" >&2
  exit 2
}

[[ $# -eq 2 ]] || usage
PLATFORM="$1"
OUT="$2"

[[ "$OUT" == /* ]] || { echo "error: output path must be absolute: $OUT" >&2; exit 2; }

TMPDIR_BUILD="$(mktemp -d "${TMPDIR:-/tmp}/omni-tailnet-build.XXXXXX")"
cleanup() {
  rm -rf "$TMPDIR_BUILD"
}
trap cleanup EXIT

find_ndk_prebuilt() {
  local candidates=()
  if [[ -n "${ANDROID_NDK_HOME:-}" ]]; then
    candidates+=("$ANDROID_NDK_HOME")
  fi
  if [[ -n "${ANDROID_NDK_ROOT:-}" ]]; then
    candidates+=("$ANDROID_NDK_ROOT")
  fi
  local roots=()
  [[ -n "${ANDROID_HOME:-}" ]] && roots+=("$ANDROID_HOME/ndk")
  [[ -n "${ANDROID_SDK_ROOT:-}" ]] && roots+=("$ANDROID_SDK_ROOT/ndk")
  roots+=("/opt/homebrew/share/android-commandlinetools/ndk" "$HOME/Library/Android/sdk/ndk")

  local root ver
  for root in "${roots[@]}"; do
    [[ -d "$root" ]] || continue
    while IFS= read -r ver; do
      [[ -n "$ver" ]] && candidates+=("$root/$ver")
    done < <(ls -1 "$root" 2>/dev/null | sort -t. -k1,1nr -k2,2nr -k3,3nr -k4,4nr)
  done

  local ndk prebuilt bin
  for ndk in "${candidates[@]}"; do
    [[ -d "$ndk/toolchains/llvm/prebuilt" ]] || continue
    for prebuilt in "$ndk"/toolchains/llvm/prebuilt/*; do
      bin="$prebuilt/bin"
      if [[ -x "$bin/aarch64-linux-android${ANDROID_API}-clang" && \
            -x "$bin/armv7a-linux-androideabi${ANDROID_API}-clang" && \
            -x "$bin/llvm-readelf" ]]; then
        echo "$prebuilt"
        return 0
      fi
    done
  done
  return 1
}

verify_android_pie() {
  local file="$1" want_machine="$2" readelf="$3"
  local header elf_type machine sections
  header="$("$readelf" -h "$file")"
  elf_type="$(awk -F: '/^[[:space:]]*Type:/{gsub(/^[ \t]+/, "", $2); print $2; exit}' <<< "$header")"
  machine="$(awk -F: '/^[[:space:]]*Machine:/{gsub(/^[ \t]+/, "", $2); print $2; exit}' <<< "$header")"
  [[ "$elf_type" == DYN* ]] || { echo "error: $file is not a PIE DYN binary ($elf_type)" >&2; exit 1; }
  [[ "$machine" == "$want_machine" ]] || { echo "error: $file machine is '$machine', expected '$want_machine'" >&2; exit 1; }
  sections="$("$readelf" -W -S "$file")"
  case "$sections" in
    *".note.android.ident"*) ;;
    *)
      echo "error: $file missing .note.android.ident (API level marker)" >&2
      exit 1
      ;;
  esac
}

case "$PLATFORM" in
  macos)
    [[ ! -d "$OUT" ]] || { echo "error: macos output must be a file path, not directory: $OUT" >&2; exit 2; }
    mkdir -p "$(dirname "$OUT")"
    ARCHS="${OMNI_TAILNET_MACOS_ARCHS:-arm64 amd64}"
    built=()
    for arch in $ARCHS; do
      case "$arch" in arm64|amd64) ;; *) echo "error: unsupported macOS arch $arch" >&2; exit 2 ;; esac
      bin="$TMPDIR_BUILD/omni-tailnet-$arch"
      echo "Building macOS $arch (CGO_ENABLED=0)..." >&2
      CGO_ENABLED=0 GOOS=darwin GOARCH="$arch" go build \
        -tags "$TAGS" -trimpath -ldflags="-s -w" \
        -o "$bin" .
      built+=("$bin")
    done
    if [[ ${#built[@]} -gt 1 ]]; then
      lipo -create "${built[@]}" -output "$TMPDIR_BUILD/omni-tailnet"
    else
      cp "${built[0]}" "$TMPDIR_BUILD/omni-tailnet"
    fi
    chmod 0755 "$TMPDIR_BUILD/omni-tailnet"
    mv -f "$TMPDIR_BUILD/omni-tailnet" "$OUT"
    chmod 0755 "$OUT"
    echo "Built macOS binary: $OUT" >&2
    ;;

  android)
    PREBUILT="$(find_ndk_prebuilt)" || {
      echo "error: no complete Android NDK found with ${ANDROID_API}-level clang and llvm-readelf." >&2
      echo "Set ANDROID_NDK_HOME or ANDROID_HOME (SDK at /opt/homebrew/share/android-commandlinetools)." >&2
      exit 1
    }
    READELF="$PREBUILT/bin/llvm-readelf"
    echo "Using NDK toolchain: $PREBUILT" >&2
    mkdir -p "$OUT/arm64-v8a" "$OUT/armeabi-v7a"

    for abi_spec in "arm64-v8a:arm64:AArch64:aarch64-linux-android" "armeabi-v7a:arm:ARM:armv7a-linux-androideabi"; do
      IFS=: read -r abi goarch machine cc_prefix <<< "$abi_spec"
      cc="$PREBUILT/bin/${cc_prefix}${ANDROID_API}-clang"
      out_so="$TMPDIR_BUILD/libomni_tailnet_${abi}.so"
      echo "Building Android $abi (API $ANDROID_API, PIE, CGO_ENABLED=1)..." >&2
      extra_env=()
      if [[ "$goarch" == "arm" ]]; then
        extra_env+=(GOARM=7)
      fi
      env GOOS=android GOARCH="$goarch" CGO_ENABLED=1 CC="$cc" "${extra_env[@]}" \
        go build -buildmode=pie -tags "$TAGS" -trimpath -ldflags="-s -w" -o "$out_so" .
      verify_android_pie "$out_so" "$machine" "$READELF"
      chmod 0755 "$out_so"
      cp "$out_so" "$OUT/$abi/$BIN_NAME.tmp"
      mv -f "$OUT/$abi/$BIN_NAME.tmp" "$OUT/$abi/$BIN_NAME"
      chmod 0755 "$OUT/$abi/$BIN_NAME"
      echo "Built Android PIE executable: $OUT/$abi/$BIN_NAME" >&2
    done
    ;;

  *)
    usage
    ;;
esac
