#!/usr/bin/env bash
# Unified Android CI verification runner mirroring iOS CI stages.
#
# Usage:
#   bash tools/ci-android.sh --fast
#   bash tools/ci-android.sh --full [--debug-jni] [--abis arm64-v8a,x86_64]
#   bash tools/ci-android.sh --jni-release-only [--debug-jni] [--abis arm64-v8a,x86_64]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ANDROID_DIR="$ROOT_DIR/android"
REQUIRED_PAGE_SIZE=16384

MODE="fast"
ABIS_CSV="arm64-v8a,x86_64"
DEBUG_JNI=0

usage() {
  cat <<'EOF'
Usage: tools/ci-android.sh [OPTIONS]

Modes:
  --fast               Run release-tools checks, JVM/Robolectric unit & UX sweep tests
                       (AndroidNativeUXSweepTest + AndroidUXFlowSweepTest), and :app:lintDebug.
                       (default)
  --full               Build native JNI libraries, run all --fast checks, assemble R8 release
                       APK (:app:assembleRelease), and verify 16 KB ELF page alignment &
                       pure 64-bit ABIs on every packaged .so library.
  --jni-release-only   Run only the JNI build, R8 :app:assembleRelease, and 16 KB ELF
                       alignment check (for sharded CI jobs alongside --fast).

Options:
  --abis <list>        Comma-separated 64-bit ABIs for JNI build (default: arm64-v8a,x86_64)
  --debug-jni          Pass --debug to tools/build-android-jni.sh (faster PR CI compilation)
  -h, --help           Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --fast)
      MODE="fast"
      ;;
    --full)
      MODE="full"
      ;;
    --jni-release-only)
      MODE="jni-release-only"
      ;;
    --abis)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "Error: --abis requires a non-empty comma-separated ABI list (e.g. arm64-v8a,x86_64)" >&2
        exit 1
      fi
      ABIS_CSV="$2"
      shift
      ;;
    --abis=*)
      ABIS_CSV="${1#*=}"
      if [ -z "$ABIS_CSV" ]; then
        echo "Error: --abis requires a non-empty comma-separated ABI list (e.g. arm64-v8a,x86_64)" >&2
        exit 1
      fi
      ;;
    --debug-jni)
      DEBUG_JNI=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

find_readelf() {
  local tool=""
  if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt" ]; then
    tool="$(find "${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt" -maxdepth 3 \( -type f -o -type l \) -name llvm-readelf 2>/dev/null | head -n 1 || true)"
  fi
  if [ -z "$tool" ] && [ -n "${ANDROID_HOME:-}" ] && [ -d "${ANDROID_HOME}/ndk" ]; then
    local latest_ndk
    latest_ndk="$(ls -1 "${ANDROID_HOME}/ndk" 2>/dev/null | sort -V | tail -n 1 || true)"
    if [ -n "$latest_ndk" ] && [ -d "${ANDROID_HOME}/ndk/${latest_ndk}/toolchains/llvm/prebuilt" ]; then
      tool="$(find "${ANDROID_HOME}/ndk/${latest_ndk}/toolchains/llvm/prebuilt" -maxdepth 3 \( -type f -o -type l \) -name llvm-readelf 2>/dev/null | head -n 1 || true)"
    fi
  fi
  if [ -z "$tool" ] && command -v llvm-readelf >/dev/null 2>&1; then
    tool="$(command -v llvm-readelf)"
  fi
  if [ -z "$tool" ] && command -v readelf >/dev/null 2>&1; then
    tool="$(command -v readelf)"
  fi
  if [ -z "$tool" ]; then
    echo "Error: could not locate llvm-readelf or readelf to verify 16 KB ELF LOAD alignment." >&2
    exit 1
  fi
  printf '%s\n' "$tool"
}

run_release_tools_check() {
  echo "==> [Android CI] Checking release & Play Store invariants (tools/test-release-tools.mjs)"
  node "$ROOT_DIR/tools/test-release-tools.mjs"
}

run_unit_and_ux_tests() {
  echo "==> [Android CI] Running JVM & Robolectric unit + UX sweep suites"
  (
    cd "$ANDROID_DIR"
    ./gradlew :core-ffi:testDebugUnitTest :app:testDebugUnitTest --stacktrace
  )
}

run_lint() {
  echo "==> [Android CI] Running Android Lint (:app:lintDebug)"
  # Use --no-daemon --max-workers=1 to avoid AGP Compose lint-cache migrated-jar races.
  (
    cd "$ANDROID_DIR"
    ./gradlew :app:lintDebug --no-daemon --max-workers=1 --stacktrace
  )
}

run_jni_build() {
  echo "==> [Android CI] Building Android JNI libraries (${ABIS_CSV}) & UniFFI Kotlin bindings"
  local args=(--abis "$ABIS_CSV")
  if [ "$DEBUG_JNI" -eq 1 ]; then
    args=(--debug "${args[@]}")
  fi
  bash "$ROOT_DIR/tools/build-android-jni.sh" "${args[@]}"
}

verify_apk_16kb_elf_alignment() {
  echo "==> [Android CI] Building R8 Release APK (:app:assembleRelease)"
  (
    cd "$ANDROID_DIR"
    ./gradlew :app:assembleRelease --stacktrace
  )

  local apk=""
  for candidate in \
    "$ANDROID_DIR/app/build/outputs/apk/release/app-release.apk" \
    "$ANDROID_DIR/app/build/outputs/apk/release/app-release-unsigned.apk"; do
    if [ -f "$candidate" ]; then
      apk="$candidate"
      break
    fi
  done

  if [ -z "$apk" ]; then
    echo "Error: release APK not found under $ANDROID_DIR/app/build/outputs/apk/release/" >&2
    exit 1
  fi

  local readelf_bin
  readelf_bin="$(find_readelf)"

  local tmp_so
  tmp_so="$(mktemp -d)"
  trap 'rm -rf "${tmp_so:-}"' RETURN

  echo "==> [Android CI] Verifying 64-bit ABIs & 16 KB ELF LOAD alignment inside $(basename "$apk")"
  unzip -q "$apk" "*.so" -d "$tmp_so"

  local found=0
  while IFS= read -r so; do
    [ -z "$so" ] && continue
    found=$((found + 1))
    case "$so" in
      */arm64-v8a/*|*/x86_64/*) ;;
      *)
        echo "Error: unexpected non-64-bit native library packaged in APK: $so" >&2
        exit 1
        ;;
    esac

    local alignments
    alignments="$("$readelf_bin" -lW "$so" | awk '$1 == "LOAD" { print $NF }')"
    if [ -z "$alignments" ]; then
      echo "Error: no ELF LOAD segments found in $so" >&2
      exit 1
    fi

    local load_count=0
    while IFS= read -r align_raw; do
      [ -z "$align_raw" ] && continue
      load_count=$((load_count + 1))
      local align_dec=$((align_raw))
      if [ "$align_dec" -lt "$REQUIRED_PAGE_SIZE" ] || [ $((align_dec % REQUIRED_PAGE_SIZE)) -ne 0 ]; then
        echo "Error: $so has LOAD segment alignment $align_raw (${align_dec} bytes), expected multiple of ${REQUIRED_PAGE_SIZE} (0x4000)." >&2
        exit 1
      fi
    done <<< "$alignments"

    if [ "$load_count" -eq 0 ]; then
      echo "Error: no ELF LOAD segments verified in $so" >&2
      exit 1
    fi
    echo "    OK 16KB (${load_count} LOAD segments): ${so#"$tmp_so"/}"
  done < <(find "$tmp_so" -name "*.so" | sort)

  if [ "$found" -lt 2 ]; then
    echo "Error: expected at least 2 packaged .so libraries (librem_ffi.so + libjnidispatch.so), found $found." >&2
    exit 1
  fi
}

case "$MODE" in
  fast)
    run_release_tools_check
    run_unit_and_ux_tests
    run_lint
    ;;
  full)
    run_jni_build
    run_release_tools_check
    run_unit_and_ux_tests
    run_lint
    verify_apk_16kb_elf_alignment
    ;;
  jni-release-only)
    run_jni_build
    verify_apk_16kb_elf_alignment
    ;;
esac

echo "==> [Android CI] All checks passed (mode=${MODE})."
