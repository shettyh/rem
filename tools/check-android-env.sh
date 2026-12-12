#!/usr/bin/env bash
# Validate the local Android native-build toolchain for rem (JDK 17+, Android SDK/ANDROID_HOME,
# NDK r27+, cmake, ninja, cargo-ndk, and 64-bit Rust Android targets).
#
# Usage:
#   bash tools/check-android-env.sh
set -euo pipefail

MIN_JDK_MAJOR=17
MIN_NDK_MAJOR=27
REQUIRED_RUST_TARGETS=(
  "aarch64-linux-android"
  "x86_64-linux-android"
)

FAILURES=0
WARNINGS=0

ok() {
  printf '[OK]   %s\n' "$1"
}

warn() {
  printf '[WARN] %s\n' "$1" >&2
  WARNINGS=$((WARNINGS + 1))
}

fail() {
  printf '[FAIL] %s\n' "$1" >&2
  if [ "${2:-}" != "" ]; then
    printf '       Fix: %s\n' "$2" >&2
  fi
  FAILURES=$((FAILURES + 1))
}

echo "==> Checking rem Android build environment"

# 1. JDK 17+
JAVA_BIN=""
if [ -n "${JAVA_HOME:-}" ] && [ -x "${JAVA_HOME}/bin/java" ]; then
  JAVA_BIN="${JAVA_HOME}/bin/java"
elif command -v java >/dev/null 2>&1; then
  JAVA_BIN="$(command -v java)"
fi

if [ -z "$JAVA_BIN" ]; then
  fail "JDK ${MIN_JDK_MAJOR}+ not found (no 'java' on PATH and JAVA_HOME is unset)." \
    "Install JDK 17+ (e.g. 'brew install openjdk@21' on macOS or 'apt-get install openjdk-21-jdk' on Linux) and set JAVA_HOME."
else
  JAVA_VER_LINE="$("$JAVA_BIN" -version 2>&1 | head -n 1 || true)"
  JAVA_VER_STR="$(printf '%s\n' "$JAVA_VER_LINE" | sed -n 's/.*"\([^"]*\)".*/\1/p')"
  JAVA_MAJOR="$(printf '%s\n' "$JAVA_VER_STR" | awk -F. '{ if ($1 == "1") print $2; else print $1 }' | sed 's/[^0-9].*//')"
  if [ -z "$JAVA_MAJOR" ] || ! [ "$JAVA_MAJOR" -eq "$JAVA_MAJOR" ] 2>/dev/null; then
    fail "Could not parse Java version from: ${JAVA_VER_LINE}" \
      "Ensure JAVA_HOME points to a valid JDK ${MIN_JDK_MAJOR}+ installation."
  elif [ "$JAVA_MAJOR" -lt "$MIN_JDK_MAJOR" ]; then
    fail "Java ${JAVA_VER_STR} found at ${JAVA_BIN}, but JDK ${MIN_JDK_MAJOR}+ is required." \
      "Install JDK 17 or 21 and point JAVA_HOME to it."
  else
    JAVAC_BIN="$(dirname "$JAVA_BIN")/javac"
    if [ ! -x "$JAVAC_BIN" ] && ! command -v javac >/dev/null 2>&1; then
      fail "Java ${JAVA_VER_STR} runtime found, but 'javac' (full JDK) is missing." \
        "Install a full JDK ${MIN_JDK_MAJOR}+ (not just a JRE) and set JAVA_HOME."
    else
      ok "JDK ${JAVA_VER_STR} (${JAVA_BIN})"
    fi
  fi
fi

# 2. ANDROID_HOME
RESOLVED_SDK="${ANDROID_HOME:-}"
if [ -z "$RESOLVED_SDK" ]; then
  SUGGESTED_SDK=""
  if [ -n "${ANDROID_SDK_ROOT:-}" ] && [ -d "${ANDROID_SDK_ROOT}" ]; then
    SUGGESTED_SDK="${ANDROID_SDK_ROOT}"
  elif [ -d "${HOME}/Library/Android/sdk" ]; then
    SUGGESTED_SDK="${HOME}/Library/Android/sdk"
  elif [ -d "${HOME}/Android/Sdk" ]; then
    SUGGESTED_SDK="${HOME}/Android/Sdk"
  fi
  if [ -n "$SUGGESTED_SDK" ]; then
    fail "ANDROID_HOME is not set (found SDK at ${SUGGESTED_SDK})." \
      "Run: export ANDROID_HOME=\"${SUGGESTED_SDK}\""
    RESOLVED_SDK="$SUGGESTED_SDK"
  else
    fail "ANDROID_HOME is not set and no Android SDK was found in default locations." \
      "Install Android SDK (API 35) via Android Studio or cmdline-tools and export ANDROID_HOME."
  fi
elif [ ! -d "$RESOLVED_SDK" ]; then
  fail "ANDROID_HOME points to a missing directory: ${RESOLVED_SDK}" \
    "Point ANDROID_HOME to your installed Android SDK directory."
  RESOLVED_SDK=""
else
  ok "ANDROID_HOME=${RESOLVED_SDK}"
  if [ ! -d "${RESOLVED_SDK}/platforms/android-35" ]; then
    warn "Android SDK Platform 35 not found under ${RESOLVED_SDK}/platforms/android-35 (needed for Gradle compileSdk/targetSdk = 35). Install with: sdkmanager \"platforms;android-35\" \"build-tools;35.0.0\""
  fi
fi

# 3. Android NDK r27+ (required for 16 KB ELF page-size alignment)
RESOLVED_NDK=""
if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "${ANDROID_NDK_HOME}" ]; then
  RESOLVED_NDK="${ANDROID_NDK_HOME}"
elif [ -n "${ANDROID_NDK_ROOT:-}" ] && [ -d "${ANDROID_NDK_ROOT}" ]; then
  RESOLVED_NDK="${ANDROID_NDK_ROOT}"
elif [ -n "$RESOLVED_SDK" ] && [ -d "${RESOLVED_SDK}/ndk" ]; then
  LATEST_NDK_NAME="$(ls -1 "${RESOLVED_SDK}/ndk" 2>/dev/null | sort -V | tail -n 1 || true)"
  if [ -n "$LATEST_NDK_NAME" ] && [ -d "${RESOLVED_SDK}/ndk/${LATEST_NDK_NAME}" ]; then
    RESOLVED_NDK="${RESOLVED_SDK}/ndk/${LATEST_NDK_NAME}"
  fi
fi

if [ -z "$RESOLVED_NDK" ]; then
  fail "Android NDK r${MIN_NDK_MAJOR}+ not found (ANDROID_NDK_HOME unset and no NDK under \$ANDROID_HOME/ndk)." \
    "Install NDK r27+ via Android Studio SDK Manager or: sdkmanager \"ndk;27.3.13750724\" and export ANDROID_NDK_HOME."
else
  NDK_REV=""
  if [ -f "${RESOLVED_NDK}/source.properties" ]; then
    NDK_REV="$(awk -F= '/^Pkg\.Revision/ { gsub(/[[:space:]]/, "", $2); print $2; exit }' "${RESOLVED_NDK}/source.properties")"
  fi
  if [ -z "$NDK_REV" ]; then
    NDK_REV="$(basename "$RESOLVED_NDK")"
  fi
  NDK_MAJOR="$(printf '%s\n' "$NDK_REV" | awk -F. '{ print $1 }' | sed 's/[^0-9].*//')"
  if [ -z "$NDK_MAJOR" ] || ! [ "$NDK_MAJOR" -eq "$NDK_MAJOR" ] 2>/dev/null; then
    fail "Could not determine NDK version at ${RESOLVED_NDK}." \
      "Install NDK r${MIN_NDK_MAJOR}+ and point ANDROID_NDK_HOME to it."
  elif [ "$NDK_MAJOR" -lt "$MIN_NDK_MAJOR" ]; then
    fail "Android NDK ${NDK_REV} at ${RESOLVED_NDK} is older than r${MIN_NDK_MAJOR} (required for 16 KB page alignment)." \
      "Install NDK r27+ (e.g. sdkmanager \"ndk;27.3.13750724\") and set ANDROID_NDK_HOME."
  else
    ok "Android NDK ${NDK_REV} (${RESOLVED_NDK})"
  fi
fi

# 4. cmake
CMAKE_BIN=""
if command -v cmake >/dev/null 2>&1; then
  CMAKE_BIN="$(command -v cmake)"
elif [ -n "$RESOLVED_SDK" ] && [ -d "${RESOLVED_SDK}/cmake" ]; then
  CMAKE_BIN="$(find "${RESOLVED_SDK}/cmake" -maxdepth 3 \( -type f -o -type l \) -name cmake 2>/dev/null | sort -V | tail -n 1 || true)"
fi
if [ -z "$CMAKE_BIN" ]; then
  fail "cmake not found on PATH or inside \$ANDROID_HOME/cmake." \
    "Install cmake (e.g. 'brew install cmake' on macOS or 'apt-get install cmake' on Linux)."
else
  CMAKE_VER="$("$CMAKE_BIN" --version 2>/dev/null | head -n 1 || true)"
  ok "${CMAKE_VER:-cmake} (${CMAKE_BIN})"
fi

# 5. ninja
NINJA_BIN=""
if command -v ninja >/dev/null 2>&1; then
  NINJA_BIN="$(command -v ninja)"
elif [ -n "$RESOLVED_SDK" ] && [ -d "${RESOLVED_SDK}/cmake" ]; then
  NINJA_BIN="$(find "${RESOLVED_SDK}/cmake" -maxdepth 3 \( -type f -o -type l \) -name ninja 2>/dev/null | sort -V | tail -n 1 || true)"
fi
if [ -z "$NINJA_BIN" ]; then
  fail "ninja not found on PATH or inside \$ANDROID_HOME/cmake." \
    "Install ninja (e.g. 'brew install ninja' on macOS or 'apt-get install ninja-build' on Linux)."
else
  NINJA_VER="$("$NINJA_BIN" --version 2>/dev/null | head -n 1 || true)"
  ok "ninja ${NINJA_VER} (${NINJA_BIN})"
fi

# 6. cargo-ndk
if ! command -v cargo >/dev/null 2>&1; then
  fail "cargo not found on PATH." \
    "Install Rust via https://rustup.rs and add ~/.cargo/bin to PATH."
elif command -v cargo-ndk >/dev/null 2>&1 && cargo ndk --help >/dev/null 2>&1; then
  CARGO_NDK_BIN="$(command -v cargo-ndk)"
  ok "cargo-ndk (${CARGO_NDK_BIN})"
else
  fail "cargo-ndk not found." \
    "Run: cargo install cargo-ndk"
fi

# 7. Rust Android targets (64-bit only: arm64-v8a + x86_64)
if ! command -v rustup >/dev/null 2>&1; then
  fail "rustup not found on PATH (needed to verify Rust Android targets)." \
    "Install Rust via https://rustup.rs and run: rustup target add ${REQUIRED_RUST_TARGETS[*]}"
else
  INSTALLED_TARGETS="$(rustup target list --installed 2>/dev/null || true)"
  MISSING_TARGETS=()
  for target in "${REQUIRED_RUST_TARGETS[@]}"; do
    if printf '%s\n' "$INSTALLED_TARGETS" | grep -qx "$target"; then
      ok "Rust target ${target}"
    else
      MISSING_TARGETS+=("$target")
    fi
  done
  if [ "${#MISSING_TARGETS[@]}" -gt 0 ]; then
    fail "Missing Rust Android target(s): ${MISSING_TARGETS[*]}" \
      "Run: rustup target add ${MISSING_TARGETS[*]}"
  fi
fi

# 8. ELF inspection tool (llvm-readelf or readelf) for 16 KB alignment verification
READELF_BIN=""
if [ -n "$RESOLVED_NDK" ]; then
  READELF_BIN="$(find "${RESOLVED_NDK}/toolchains/llvm/prebuilt" -maxdepth 3 \( -type f -o -type l \) -name llvm-readelf 2>/dev/null | head -n 1 || true)"
fi
if [ -z "$READELF_BIN" ]; then
  if command -v llvm-readelf >/dev/null 2>&1; then
    READELF_BIN="$(command -v llvm-readelf)"
  elif command -v readelf >/dev/null 2>&1; then
    READELF_BIN="$(command -v readelf)"
  fi
fi
if [ -z "$READELF_BIN" ]; then
  warn "Neither NDK llvm-readelf nor readelf found; 16 KB ELF alignment verification in tools/build-android-jni.sh requires one."
else
  ok "ELF readelf (${READELF_BIN})"
fi

echo ""
if [ "$FAILURES" -gt 0 ]; then
  echo "==> Android environment check failed (${FAILURES} failure(s), ${WARNINGS} warning(s))." >&2
  exit 1
fi
echo "==> Android environment looks good (${WARNINGS} warning(s))."
