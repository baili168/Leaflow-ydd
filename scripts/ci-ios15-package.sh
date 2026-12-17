#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source OpenJdkMobile/scripts/ios_build_common.sh
tools="$HOME/.local/legado-toolchain"
mobile="$tools/src/openjdk-mobile"
export PATH="$tools/tools/bin:$PATH"
export LEAFLOW_HOST_BIN="$mobile/build/leaflow-host/images/jdk/bin"
if [[ ${1:-} == host ]]; then
mkdir -p "$tools/jdk21/Contents" "$tools/tools/bin" "$tools/downloads" "$mobile"
ln -s "$JAVA_HOME" "$tools/jdk21/Contents/Home"
brew install autoconf m4 make
ln -s "$(brew --prefix make)/bin/gmake" "$tools/tools/bin/make"
ln -s "$(brew --prefix m4)/bin/m4" "$tools/tools/bin/m4"
ln -s "$(brew --prefix autoconf)/bin/autoconf" "$tools/tools/bin/autoconf"
curl --retry 3 -fsSL https://services.gradle.org/distributions/gradle-8.13-bin.zip -o "$tools/downloads/gradle-8.13-bin.zip"
git -C "$mobile" init
git -C "$mobile" fetch --depth 1 https://github.com/openjdk/mobile.git c13417aa36f8f44755d0984b58aa735d0b41f233
git -C "$mobile" checkout --detach FETCH_HEAD
python3 scripts/patch-openjdk-zero.py "$mobile/src/hotspot/os_cpu/bsd_zero/os_bsd_zero.cpp" "$mobile/src/hotspot"
python3 scripts/patch-openjdk-jimage.py "$mobile/src/java.base/share/native/libjimage/imageDecompressor.cpp"
python3 scripts/patch-openjdk-framework.py "$mobile"
bash OpenJdkMobile/scripts/setup_toolchain.sh
if [[ ! -x "$LEAFLOW_HOST_BIN/jmod" ]]; then
(
  cd "$mobile"
  bash configure --with-conf-name=leaflow-host --with-boot-jdk="$tools/jdk26/Contents/Home" \
    --disable-warnings-as-errors --with-native-debug-symbols=none
  make CONF=leaflow-host JOBS="$(sysctl -n hw.ncpu)" jdk-image
)
fi
"$LEAFLOW_HOST_BIN/jmod" --version
python3 scripts/check-jvm-options.py "$LEAFLOW_HOST_BIN/java"
exit 0
fi
if [[ ${1:-} == simulator ]]; then
  bash OpenJdkMobile/scripts/build_openjdk_ios.sh sim-x86_64
  SIMULATOR_ONLY=1 bash LegadoJvmEngine/scripts/build_xcframework.sh
  exit 0
fi
if [[ ${1:-} == engine ]]; then
bash OpenJdkMobile/scripts/build_openjdk_ios.sh device
DEVICE_ONLY=1 bash LegadoJvmEngine/scripts/build_xcframework.sh
exit 0
fi
[[ ${1:-} == app ]] || { echo 'Expected host, engine, or app' >&2; exit 2; }
xcodebuild -project Leaflow.xcodeproj -scheme Leaflow -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath "$PWD/build/DerivedData" \
  CODE_SIGNING_ALLOWED=NO build
app="$PWD/build/DerivedData/Build/Products/Release-iphoneos/Leaflow.app"
framework="$app/Frameworks/LegadoCoreEngine.framework"
ios_verify_macho "$app/Leaflow" arm64 2
ios_verify_macho "$framework/LegadoCoreEngine" arm64 2
test "$(plutil -extract MinimumOSVersion raw "$app/Info.plist")" = "$IOS_MIN_VERSION"
test -s "$framework/lib/legado-core-all.jar"
test -s "$framework/lib/lib/modules"
mkdir -p build/Payload
ditto "$app" build/Payload/Leaflow.app
(cd build && ditto -c -k --keepParent Payload Leaflow-unsigned.ipa && unzip -tq Leaflow-unsigned.ipa && shasum -a 256 Leaflow-unsigned.ipa)
