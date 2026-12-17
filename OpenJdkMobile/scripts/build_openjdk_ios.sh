#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ios_build_common.sh"

MODE="${1:-sim-x86_64}" # sim-x86_64 | sim-arm64 | device | all
TOOLCHAIN_ROOT="$HOME/.local/legado-toolchain"
export PATH="$TOOLCHAIN_ROOT/tools/bin:$PATH"

JDK26_HOME="$TOOLCHAIN_ROOT/jdk26/Contents/Home"
MOBILE_SRC="$TOOLCHAIN_ROOT/src/openjdk-mobile"
LIBFFI_OUT="$TOOLCHAIN_ROOT/libffi-ios"
CUPS_INC="$(xcrun --sdk macosx --show-sdk-path)/usr/include"
NCPU="$(sysctl -n hw.ncpu)"

if [ ! -d "$MOBILE_SRC" ]; then
  echo "ERROR: $MOBILE_SRC not found. Run OpenJdkMobile/scripts/setup_toolchain.sh first." >&2
  exit 1
fi

build_slice() {
  local conf_name="$1"
  local target_triple="$2"
  local sdk_name="$3"
  local ffi_dir="$4"
  local extra_flags="$5"
  local cpp_arch="$6"

  local sdk_path
  sdk_path="$(xcrun --sdk "$sdk_name" --show-sdk-path)"
  local platform=7
  if [ "$sdk_name" = "iphoneos" ]; then platform=2; fi
  ios_require_target_stamp "$ffi_dir"
  ios_verify_macho "$ffi_dir/libffi.a" "$cpp_arch" "$platform"

  local build_dir="$MOBILE_SRC/build/$conf_name"
  local build_signature
  build_signature="$(
    {
      printf '%s\n' "$IOS_MIN_VERSION" "$target_triple" "$sdk_path" "$extra_flags" "$cpp_arch" "$JDK26_HOME"
      xcrun --sdk "$sdk_name" --show-sdk-version
      xcrun clang --version
      git -C "$MOBILE_SRC" rev-parse HEAD
      # Local port fixes change source without changing the pinned upstream SHA.
      git -C "$MOBILE_SRC" diff --binary HEAD -- src | shasum -a 256
      printf '%s\n' "${LEAFLOW_HOST_BIN:-}"
      shasum -a 256 "$SCRIPT_DIR/build_openjdk_ios.sh" "$SCRIPT_DIR/ios_build_common.sh" "$ffi_dir/libffi.a"
    } | shasum -a 256 | awk '{print $1}'
  )"
  if [ ! -f "$build_dir/.build-signature" ] || [ "$(cat "$build_dir/.build-signature")" != "$build_signature" ]; then
    echo ">>> Invalidating $conf_name (deployment target/build inputs changed); clean rebuild required."
    [[ "$build_dir" == "$MOBILE_SRC/build/$conf_name" && "$conf_name" == ios*-zero-release ]] || {
      echo 'Refusing to clean an unexpected native build directory' >&2; exit 1;
    }
    rm -rf "$build_dir"
  fi
  # A failed or interrupted rebuild must never leave a trusted deployment stamp.
  rm -f "$build_dir/.ios-deployment-target"

  echo "============================================================"
  echo ">>> Configuring OpenJDK Mobile: $conf_name ($target_triple)"
  echo "============================================================"
  (
    cd "$MOBILE_SRC"
    if [ ! -f "build/$conf_name/spec.gmk" ]; then
      local -a cfg_args=(
        --with-conf-name="$conf_name"
        --with-boot-jdk="$JDK26_HOME"
        --with-jobs="$NCPU"
        --disable-warnings-as-errors
        --enable-headless-only
        --openjdk-target="$target_triple"
        --with-jvm-variants=zero
        --with-sysroot="$sdk_path"
        --with-libffi-include="$ffi_dir/include"
        --with-libffi-lib="$ffi_dir"
        --with-cups-include="$CUPS_INC"
      )
      if [ -n "${LEAFLOW_HOST_BIN:-}" ]; then
        cfg_args+=(--with-build-jdk="${LEAFLOW_HOST_BIN%/bin}")
      fi
      if [ -n "$extra_flags" ]; then
        cfg_args+=(
          --with-extra-cflags="$extra_flags"
          --with-extra-cxxflags="$extra_flags"
          --with-extra-ldflags="$extra_flags"
        )
      fi
      if [ -n "$cpp_arch" ]; then
        CPP="/usr/bin/clang -arch $cpp_arch -E" CXXCPP="/usr/bin/clang++ -arch $cpp_arch -E" \
          bash configure "${cfg_args[@]}"
      else
        bash configure "${cfg_args[@]}"
      fi
    else
      echo ">>> Reusing existing configure: build/$conf_name/spec.gmk"
    fi

    echo ">>> Building static-libs-image for $conf_name..."
    # Runtime jimage assembly needs the target platform's compiled Java module
    # classes as well as the interpreter/native static libraries.
    make CONF="$conf_name" JOBS="$NCPU" java static-libs-image
  )

  local archive
  while IFS= read -r -d '' archive; do
    ios_verify_macho "$archive" "$cpp_arch" "$platform"
  done < <(find "$build_dir/images/static-libs/lib" -name '*.a' -print0)
  ios_verify_macho "$build_dir/images/static-libs/lib/zero/libjvm.a" "$cpp_arch" "$platform"
  echo "$build_signature" > "$build_dir/.build-signature"
  echo "$IOS_MIN_VERSION" > "$build_dir/.ios-deployment-target"

  echo ">>> Static libs produced for $conf_name:"
  ls -lh "$MOBILE_SRC/build/$conf_name/images/static-libs/lib/"*.a "$MOBILE_SRC/build/$conf_name/images/static-libs/lib/zero/libjvm.a"
}

case "$MODE" in
  sim-x86_64)
    build_slice \
      "iossim-x86_64-zero-release" \
      "x86_64-macos-ios" \
      "iphonesimulator" \
      "$LIBFFI_OUT/simulator-x86_64" \
      "-target x86_64-apple-ios$IOS_MIN_VERSION-simulator -mios-simulator-version-min=$IOS_MIN_VERSION" \
      "x86_64"
    ;;
  sim-arm64)
    build_slice \
      "iossim-arm64-zero-release" \
      "aarch64-macos-ios" \
      "iphonesimulator" \
      "$LIBFFI_OUT/simulator-arm64" \
      "-target arm64-apple-ios$IOS_MIN_VERSION-simulator -mios-simulator-version-min=$IOS_MIN_VERSION" \
      "arm64"
    ;;
  device)
    build_slice \
      "ios-aarch64-zero-release" \
      "aarch64-macos-ios" \
      "iphoneos" \
      "$LIBFFI_OUT/device" \
      "-target arm64-apple-ios$IOS_MIN_VERSION -mios-version-min=$IOS_MIN_VERSION" \
      "arm64"
    ;;
  all)
    "$0" sim-x86_64
    "$0" device
    ;;
  *)
    echo "Usage: $0 [sim-x86_64|sim-arm64|device|all]" >&2
    exit 1
    ;;
esac
