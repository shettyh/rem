#!/usr/bin/env bash
# Build Android 64-bit JNI shared libraries (`librem_ffi.so`) with 16 KB ELF page alignment
# and generate UniFFI Kotlin bindings into `android/core-ffi/src/main/generated/`.
#
# Usage:
#   bash tools/build-android-jni.sh [--debug] [--abis arm64-v8a,x86_64] [--bindings-only]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="$ROOT_DIR/src-tauri/Cargo.toml"
TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT_DIR/src-tauri/target}"
OUT_JNILIBS_DIR="${REM_ANDROID_JNILIBS_DIR:-$ROOT_DIR/android/core-ffi/src/main/jniLibs}"
OUT_GENERATED_DIR="${REM_ANDROID_GENERATED_DIR:-$ROOT_DIR/android/core-ffi/src/main/generated}"
TMP_BINDINGS="$TARGET_DIR/uniffi-android"
ANDROID_MIN_SDK="${ANDROID_MIN_SDK:-34}"
REQUIRED_PAGE_SIZE=16384

PROFILE="release"
CARGO_PROFILE_FLAG="--release"
ABIS_CSV="arm64-v8a,x86_64"
BINDINGS_ONLY=0

usage() {
  cat <<'EOF'
Usage: tools/build-android-jni.sh [OPTIONS]

Options:
  --debug            Build debug profile instead of release
  --abis <list>      Comma-separated 64-bit Android ABIs (default: arm64-v8a,x86_64)
  --bindings-only    Skip Android NDK builds; generate Kotlin bindings from host rem-ffi lib
  -h, --help         Show this help message
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --debug)
      PROFILE="debug"
      CARGO_PROFILE_FLAG=""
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
    --bindings-only)
      BINDINGS_ONLY=1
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

resolve_android_sdk_and_ndk() {
  if [ -z "${ANDROID_HOME:-}" ]; then
    if [ -n "${ANDROID_SDK_ROOT:-}" ] && [ -d "${ANDROID_SDK_ROOT}" ]; then
      export ANDROID_HOME="${ANDROID_SDK_ROOT}"
    elif [ -d "${HOME}/Library/Android/sdk" ]; then
      export ANDROID_HOME="${HOME}/Library/Android/sdk"
    elif [ -d "${HOME}/Android/Sdk" ]; then
      export ANDROID_HOME="${HOME}/Android/Sdk"
    else
      echo "Error: ANDROID_HOME is not set. Run 'bash tools/check-android-env.sh' for setup instructions." >&2
      exit 1
    fi
  fi

  if [ -z "${ANDROID_NDK_HOME:-}" ]; then
    if [ -n "${ANDROID_NDK_ROOT:-}" ] && [ -d "${ANDROID_NDK_ROOT}" ]; then
      export ANDROID_NDK_HOME="${ANDROID_NDK_ROOT}"
    elif [ -d "${ANDROID_HOME}/ndk" ]; then
      local latest_ndk
      latest_ndk="$(ls -1 "${ANDROID_HOME}/ndk" 2>/dev/null | sort -V | tail -n 1 || true)"
      if [ -n "$latest_ndk" ] && [ -d "${ANDROID_HOME}/ndk/${latest_ndk}" ]; then
        export ANDROID_NDK_HOME="${ANDROID_HOME}/ndk/${latest_ndk}"
      fi
    fi
  fi

  if [ -z "${ANDROID_NDK_HOME:-}" ] || [ ! -d "${ANDROID_NDK_HOME}" ]; then
    echo "Error: Android NDK r27+ not found. Run 'bash tools/check-android-env.sh' for setup instructions." >&2
    exit 1
  fi

  if [ -f "${ANDROID_NDK_HOME}/source.properties" ]; then
    local ndk_rev ndk_major
    ndk_rev="$(awk -F= '/^Pkg\.Revision/ { gsub(/[[:space:]]/, "", $2); print $2; exit }' "${ANDROID_NDK_HOME}/source.properties")"
    ndk_major="$(printf '%s\n' "$ndk_rev" | awk -F. '{ print $1 }' | sed 's/[^0-9].*//')"
    if [ -n "$ndk_major" ] && [ "$ndk_major" -lt 27 ] 2>/dev/null; then
      echo "Error: Android NDK ${ndk_rev} is older than r27 (required for 16 KB ELF alignment)." >&2
      exit 1
    fi
  fi

  if ! command -v cargo-ndk >/dev/null 2>&1; then
    echo "Error: cargo-ndk is not installed. Run 'cargo install cargo-ndk'." >&2
    exit 1
  fi
}

find_readelf() {
  local tool=""
  if [ -n "${ANDROID_NDK_HOME:-}" ]; then
    tool="$(find "${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt" -maxdepth 3 \( -type f -o -type l \) -name llvm-readelf 2>/dev/null | head -n 1 || true)"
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

verify_16kb_elf_alignment() {
  local readelf_bin="$1"
  local so_path="$2"

  if [ ! -f "$so_path" ]; then
    echo "Error: expected JNI library missing at ${so_path}" >&2
    exit 1
  fi

  local alignments
  alignments="$("$readelf_bin" -lW "$so_path" | awk '$1 == "LOAD" { print $NF }')"
  if [ -z "$alignments" ]; then
    echo "Error: no ELF LOAD program headers found in ${so_path}" >&2
    exit 1
  fi

  local count=0
  while IFS= read -r align_raw; do
    [ -z "$align_raw" ] && continue
    count=$((count + 1))
    local align_dec=$((align_raw))
    if [ "$align_dec" -lt "$REQUIRED_PAGE_SIZE" ] || [ $((align_dec % REQUIRED_PAGE_SIZE)) -ne 0 ]; then
      echo "Error: ${so_path} has LOAD segment with alignment ${align_raw} (${align_dec} bytes), expected multiple of ${REQUIRED_PAGE_SIZE} (0x4000)." >&2
      exit 1
    fi
  done <<< "$alignments"

  if [ "$count" -eq 0 ]; then
    echo "Error: no ELF LOAD segments inspected in ${so_path}" >&2
    exit 1
  fi

  echo "    Verified 16 KB ELF LOAD alignment (${count} LOAD segments): ${so_path}"
}

generate_kotlin_bindings() {
  local bindgen_lib="$1"

  echo "==> Generating UniFFI Kotlin bindings from ${bindgen_lib}"
  rm -rf "$TMP_BINDINGS"
  mkdir -p "$TMP_BINDINGS" "$OUT_GENERATED_DIR/uniffi/rem_ffi"

  (
    cd "$ROOT_DIR/src-tauri"
    if [ -f "$ROOT_DIR/android/core-ffi/uniffi-kotlin.toml" ]; then
      cargo run --release -p uniffi-bindgen --bin uniffi-bindgen -- \
        generate --no-format --config "$ROOT_DIR/android/core-ffi/uniffi-kotlin.toml" \
        --library "$bindgen_lib" --language kotlin --out-dir "$TMP_BINDINGS"
    else
      cargo run --release -p uniffi-bindgen --bin uniffi-bindgen -- \
        generate --no-format --library "$bindgen_lib" --language kotlin --out-dir "$TMP_BINDINGS"
    fi
  )

  if [ ! -f "$TMP_BINDINGS/uniffi/rem_ffi/rem_ffi.kt" ]; then
    echo "Error: uniffi-bindgen did not produce uniffi/rem_ffi/rem_ffi.kt" >&2
    exit 1
  fi

  cp "$TMP_BINDINGS/uniffi/rem_ffi/rem_ffi.kt" "$OUT_GENERATED_DIR/uniffi/rem_ffi/rem_ffi.kt"
  echo "==> Kotlin bindings written to $OUT_GENERATED_DIR/uniffi/rem_ffi/rem_ffi.kt"
}

if [ "$BINDINGS_ONLY" -eq 1 ]; then
  echo "==> Building host rem-ffi ($PROFILE) for UniFFI Kotlin binding generation (--bindings-only)"
  cargo build --manifest-path "$MANIFEST" -p rem-ffi --lib $CARGO_PROFILE_FLAG

  HOST_LIB=""
  for candidate in \
    "$TARGET_DIR/$PROFILE/librem_ffi.dylib" \
    "$TARGET_DIR/$PROFILE/librem_ffi.so" \
    "$TARGET_DIR/$PROFILE/rem_ffi.dll"; do
    if [ -f "$candidate" ]; then
      HOST_LIB="$candidate"
      break
    fi
  done

  if [ -z "$HOST_LIB" ]; then
    echo "Error: could not find built host rem_ffi library under $TARGET_DIR/$PROFILE" >&2
    exit 1
  fi

  generate_kotlin_bindings "$HOST_LIB"
  exit 0
fi

# Parse and validate requested ABIs (64-bit only per minSdk 34 / Google Play 64-bit contract)
IFS=',' read -r -a REQUESTED_ABIS <<< "$ABIS_CSV"
ABIS=()
for raw_abi in "${REQUESTED_ABIS[@]}"; do
  abi="$(printf '%s' "$raw_abi" | tr -d '[:space:]')"
  [ -z "$abi" ] && continue
  case "$abi" in
    arm64-v8a|x86_64)
      ABIS+=("$abi")
      ;;
    *)
      echo "Error: unsupported ABI '${abi}'. rem Android supports 64-bit ABIs only: arm64-v8a, x86_64." >&2
      exit 1
      ;;
  esac
done

if [ "${#ABIS[@]}" -eq 0 ]; then
  echo "Error: no valid ABIs specified." >&2
  exit 1
fi

resolve_android_sdk_and_ndk
READELF_BIN="$(find_readelf)"

mkdir -p "$OUT_JNILIBS_DIR"

PAGE_SIZE_FLAG="-C link-arg=-Wl,-z,max-page-size=16384"
FIRST_BUILT_SO=""

for abi in "${ABIS[@]}"; do
  echo "==> Building rem-ffi ($PROFILE, API ${ANDROID_MIN_SDK}) for ${abi} with 16 KB page alignment"
  case "$abi" in
    arm64-v8a)
      TARGET_FLAGS="${CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS:-} ${PAGE_SIZE_FLAG}"
      (
        cd "$ROOT_DIR/src-tauri"
        CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="$TARGET_FLAGS" \
          cargo ndk -t "$abi" --platform "$ANDROID_MIN_SDK" -o "$OUT_JNILIBS_DIR" -- \
            build -p rem-ffi --lib $CARGO_PROFILE_FLAG
      )
      ;;
    x86_64)
      TARGET_FLAGS="${CARGO_TARGET_X86_64_LINUX_ANDROID_RUSTFLAGS:-} ${PAGE_SIZE_FLAG}"
      (
        cd "$ROOT_DIR/src-tauri"
        CARGO_TARGET_X86_64_LINUX_ANDROID_RUSTFLAGS="$TARGET_FLAGS" \
          cargo ndk -t "$abi" --platform "$ANDROID_MIN_SDK" -o "$OUT_JNILIBS_DIR" -- \
            build -p rem-ffi --lib $CARGO_PROFILE_FLAG
      )
      ;;
  esac

  BUILT_SO="$OUT_JNILIBS_DIR/$abi/librem_ffi.so"
  verify_16kb_elf_alignment "$READELF_BIN" "$BUILT_SO"

  if [ -z "$FIRST_BUILT_SO" ]; then
    FIRST_BUILT_SO="$BUILT_SO"
  fi
done

generate_kotlin_bindings "$FIRST_BUILT_SO"

echo "==> Done: built JNI libraries in $OUT_JNILIBS_DIR for [${ABIS[*]}]"
