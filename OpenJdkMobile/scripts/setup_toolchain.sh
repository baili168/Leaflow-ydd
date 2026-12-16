#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ios_build_common.sh"

TOOLCHAIN_ROOT="$HOME/.local/legado-toolchain"
DL_DIR="$TOOLCHAIN_ROOT/downloads"
TOOLS_PREFIX="$TOOLCHAIN_ROOT/tools"
SRC_DIR="$TOOLCHAIN_ROOT/src"
mkdir -p "$DL_DIR" "$TOOLS_PREFIX/bin" "$SRC_DIR"
export PATH="$TOOLS_PREFIX/bin:$PATH"

fetch() {
  local url="$1"
  local out="$2"
  if [ ! -f "$out" ]; then
    echo ">>> Downloading $(basename "$out")..."
    curl --retry 5 --retry-delay 2 -fL --progress-bar "$url" -o "$out.tmp"
    mv "$out.tmp" "$out"
  fi
}

# 1. OpenJDK 26.0.2 (macOS x64 Boot JDK for openjdk/mobile, via fast HuaweiCloud mirror)
JDK26_DIR="$TOOLCHAIN_ROOT/jdk26"
if [ ! -x "$JDK26_DIR/Contents/Home/bin/java" ]; then
  JDK26_TGZ="$DL_DIR/openjdk-26.0.2_macos-x64_bin.tar.gz"
  rm -f "$DL_DIR/OpenJDK26U-jdk_x64_mac_hotspot_26.0.2.1_1.tar.gz.tmp"
  fetch "https://mirrors.huaweicloud.com/openjdk/26.0.2/openjdk-26.0.2_macos-x64_bin.tar.gz" "$JDK26_TGZ"
  rm -rf "$JDK26_DIR" "$DL_DIR/jdk26-extract"
  mkdir -p "$DL_DIR/jdk26-extract"
  tar xzf "$JDK26_TGZ" -C "$DL_DIR/jdk26-extract"
  mv "$DL_DIR/jdk26-extract"/jdk-* "$JDK26_DIR"
  rmdir "$DL_DIR/jdk26-extract"
fi
echo ">>> Boot JDK 26: $("$JDK26_DIR/Contents/Home/bin/java" -version 2>&1 | head -n 1)"

# 2. GNU M4 1.4.19 (required by autoconf 2.72)
if [ ! -x "$TOOLS_PREFIX/bin/m4" ]; then
  M4_TGZ="$DL_DIR/m4-1.4.19.tar.gz"
  fetch "https://mirrors.aliyun.com/gnu/m4/m4-1.4.19.tar.gz" "$M4_TGZ"
  rm -rf "$SRC_DIR/m4-1.4.19"
  tar xzf "$M4_TGZ" -C "$SRC_DIR"
  (cd "$SRC_DIR/m4-1.4.19" && ./configure --prefix="$TOOLS_PREFIX" --quiet && make -j"$(sysctl -n hw.ncpu)" >/dev/null && make install >/dev/null)
fi
echo ">>> M4: $("$TOOLS_PREFIX/bin/m4" --version | head -n 1)"

# 3. GNU Autoconf 2.72 (required by OpenJDK configure)
if [ ! -x "$TOOLS_PREFIX/bin/autoconf" ]; then
  AC_TGZ="$DL_DIR/autoconf-2.72.tar.gz"
  fetch "https://mirrors.aliyun.com/gnu/autoconf/autoconf-2.72.tar.gz" "$AC_TGZ"
  rm -rf "$SRC_DIR/autoconf-2.72"
  tar xzf "$AC_TGZ" -C "$SRC_DIR"
  (cd "$SRC_DIR/autoconf-2.72" && M4="$TOOLS_PREFIX/bin/m4" ./configure --prefix="$TOOLS_PREFIX" --quiet && make -j"$(sysctl -n hw.ncpu)" >/dev/null && make install >/dev/null)
fi
echo ">>> Autoconf: $("$TOOLS_PREFIX/bin/autoconf" --version | head -n 1)"

# 4. GNU Make 4.4.1 (OpenJDK requires GNU Make >= 4.0)
if [ ! -x "$TOOLS_PREFIX/bin/make" ]; then
  MAKE_TGZ="$DL_DIR/make-4.4.1.tar.gz"
  fetch "https://mirrors.aliyun.com/gnu/make/make-4.4.1.tar.gz" "$MAKE_TGZ"
  rm -rf "$SRC_DIR/make-4.4.1"
  tar xzf "$MAKE_TGZ" -C "$SRC_DIR"
  (cd "$SRC_DIR/make-4.4.1" && ./configure --prefix="$TOOLS_PREFIX" --quiet && make -j"$(sysctl -n hw.ncpu)" >/dev/null && make install >/dev/null)
fi
echo ">>> GNU Make: $("$TOOLS_PREFIX/bin/make" --version | head -n 1)"

# 5. Gradle 8.13 (for building unmodified Legado Kotlin core JAR)
GRADLE_DIR="$TOOLCHAIN_ROOT/gradle"
if [ ! -x "$GRADLE_DIR/bin/gradle" ]; then
  GRADLE_ZIP="$DL_DIR/gradle-8.13-bin.zip"
  fetch "https://mirrors.cloud.tencent.com/gradle/gradle-8.13-bin.zip" "$GRADLE_ZIP"
  rm -rf "$GRADLE_DIR" "$DL_DIR/gradle-extract"
  mkdir -p "$DL_DIR/gradle-extract"
  unzip -q "$GRADLE_ZIP" -d "$DL_DIR/gradle-extract"
  mv "$DL_DIR/gradle-extract"/gradle-* "$GRADLE_DIR"
  rmdir "$DL_DIR/gradle-extract"
fi
echo ">>> Gradle: $(JAVA_HOME="$TOOLCHAIN_ROOT/jdk21/Contents/Home" "$GRADLE_DIR/bin/gradle" --version | grep '^Gradle ')"

# 6. libffi 3.5.2 (clean autotools cross-build for iOS device arm64 + simulator x86_64/arm64)
LIBFFI_OUT="$TOOLCHAIN_ROOT/libffi-ios"
# Missing stamps (including all pre-iOS-15 builds), script/SDK/compiler changes,
# or incompatible archive metadata force all slices to be rebuilt.
FFI_SIGNATURE="$(
  {
    echo "$IOS_MIN_VERSION"
    shasum -a 256 "$SCRIPT_DIR/setup_toolchain.sh" "$SCRIPT_DIR/ios_build_common.sh"
    xcrun clang --version
    for sdk in iphoneos iphonesimulator; do
      xcrun --sdk "$sdk" --show-sdk-path
      xcrun --sdk "$sdk" --show-sdk-version
    done
  } | shasum -a 256 | awk '{print $1}'
)"
if [ ! -f "$LIBFFI_OUT/.build-signature" ] || [ "$(cat "$LIBFFI_OUT/.build-signature")" != "$FFI_SIGNATURE" ] ||
   ! ios_require_target_stamp "$LIBFFI_OUT/device" ||
   ! ios_require_target_stamp "$LIBFFI_OUT/simulator-x86_64" ||
   ! ios_require_target_stamp "$LIBFFI_OUT/simulator-arm64" ||
   ! ios_verify_macho "$LIBFFI_OUT/device/libffi.a" arm64 2 ||
   ! ios_verify_macho "$LIBFFI_OUT/simulator-x86_64/libffi.a" x86_64 7 ||
   ! ios_verify_macho "$LIBFFI_OUT/simulator-arm64/libffi.a" arm64 7; then
  echo ">>> Invalidating libffi cache; rebuilding for iOS $IOS_MIN_VERSION..."
  rm -f "$LIBFFI_OUT/.build-signature"
  FFI_TGZ="$DL_DIR/libffi-3.5.2.tar.gz"
  fetch "https://github.com/libffi/libffi/releases/download/v3.5.2/libffi-3.5.2.tar.gz" "$FFI_TGZ"
  rm -rf "$SRC_DIR/libffi-3.5.2"
  tar xzf "$FFI_TGZ" -C "$SRC_DIR"

  build_libffi_slice() {
    local name="$1"
    local host_triple="$2"
    local sdk="$3"
    local arch="$4"
    local minflag="$5"
    local sdk_path
    sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
    local bdir="$SRC_DIR/libffi-3.5.2/build-$name"
    local prefix="$LIBFFI_OUT/$name"
    rm -rf "$bdir" "$prefix"
    mkdir -p "$bdir" "$prefix/include"
    local cc
    cc="$(xcrun --sdk "$sdk" --find clang)"
    local cflags="-arch $arch -isysroot $sdk_path $minflag -O2"
    echo ">>> Building libffi 3.5.2 ($name)..."
    (
      cd "$bdir"
      CC="$cc" CXX="$cc++" CFLAGS="$cflags" CXXFLAGS="$cflags" LDFLAGS="$cflags" \
        ../configure --host="$host_triple" --prefix="$prefix/stage" \
        --enable-static --disable-shared --disable-docs --quiet
      make -j"$(sysctl -n hw.ncpu)" >/dev/null
      make install >/dev/null
    )
    cp "$prefix/stage/lib/libffi.a" "$prefix/libffi.a"
    cp "$prefix/stage/include/"*.h "$prefix/include/"
    rm -rf "$prefix/stage"
    local platform=7
    if [ "$sdk" = "iphoneos" ]; then platform=2; fi
    ios_verify_macho "$prefix/libffi.a" "$arch" "$platform"
    echo "$IOS_MIN_VERSION" > "$prefix/.ios-deployment-target"
  }

  build_libffi_slice "device" "aarch64-apple-darwin" "iphoneos" "arm64" "-mios-version-min=$IOS_MIN_VERSION"
  build_libffi_slice "simulator-x86_64" "x86_64-apple-darwin" "iphonesimulator" "x86_64" "-mios-simulator-version-min=$IOS_MIN_VERSION"
  build_libffi_slice "simulator-arm64" "aarch64-apple-darwin" "iphonesimulator" "arm64" "-mios-simulator-version-min=$IOS_MIN_VERSION"
  echo "$FFI_SIGNATURE" > "$LIBFFI_OUT/.build-signature"
fi
echo ">>> libffi device:     $(lipo -info "$LIBFFI_OUT/device/libffi.a")"
echo ">>> libffi sim-x86_64: $(lipo -info "$LIBFFI_OUT/simulator-x86_64/libffi.a")"
echo ">>> libffi sim-arm64:  $(lipo -info "$LIBFFI_OUT/simulator-arm64/libffi.a")"

# 7. Shallow clone openjdk/mobile
MOBILE_SRC="$SRC_DIR/openjdk-mobile"
if [ ! -d "$MOBILE_SRC/.git" ]; then
  echo ">>> Shallow cloning openjdk/mobile..."
  git clone --depth 1 https://github.com/openjdk/mobile.git "$MOBILE_SRC"
fi
echo ">>> openjdk/mobile HEAD: $(git -C "$MOBILE_SRC" log -1 --oneline)"
echo ">>> ALL TOOLCHAIN PREREQUISITES READY!"
