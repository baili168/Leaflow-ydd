#!/usr/bin/env bash
# Exercise deployment validation without Xcode or prebuilt Mach-O files.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/ios_build_common.sh"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
touch "$TEST_DIR/libtest.a"

xcrun() {
  case "$1" in
    lipo)
      [[ $# == 4 && $2 == "$TEST_DIR/libtest.a" && $3 == -verify_arch && $4 == arm64 ]] || return 1
      return "${MOCK_ARCH_STATUS:-0}" ;;
    otool) printf '%s\n' "$MOCK_LOAD_COMMANDS" ;;
    *) return 1 ;;
  esac
}

expect_accept() {
  ios_verify_macho "$TEST_DIR/libtest.a" arm64 "$1"
}

expect_reject() {
  if ios_verify_macho "$TEST_DIR/libtest.a" arm64 "$1" 2>/dev/null; then
    echo "FAIL: accepted incompatible metadata: $MOCK_LOAD_COMMANDS" >&2
    exit 1
  fi
}

MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nplatform 2\nminos 15.0'
expect_accept 2
MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nplatform 7\nminos 15.0'
expect_accept 7
MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nplatform IOSSIMULATOR\nminos 15.0'
expect_accept 7
MOCK_LOAD_COMMANDS=$'cmd LC_VERSION_MIN_IPHONEOS\nversion 14.0'
expect_accept 2
MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nplatform 2\nminos 16.0'
expect_reject 2
MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nplatform 2\nminos 15.1'
expect_reject 2
MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nplatform 2\nminos unknown'
expect_reject 2
MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nminos 15.0'
expect_reject 2
MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nplatform 2\nminos 15.0\ncmd LC_BUILD_VERSION\nplatform 2\nminos 16.0'
expect_reject 2
MOCK_LOAD_COMMANDS=$'cmd LC_BUILD_VERSION\nplatform 2\nminos 15.0'
expect_reject 7
MOCK_LOAD_COMMANDS=$'cmd LC_VERSION_MIN_MACOSX\nversion 10.15'
expect_reject 2
MOCK_LOAD_COMMANDS='archive with no deployment metadata'
expect_reject 2
MOCK_ARCH_STATUS=1
expect_reject 2
unset MOCK_ARCH_STATUS

if ios_require_target_stamp "$TEST_DIR" 2>/dev/null; then
  echo 'FAIL: accepted missing deployment stamp' >&2
  exit 1
fi
echo '16.0' > "$TEST_DIR/.ios-deployment-target"
if ios_require_target_stamp "$TEST_DIR" 2>/dev/null; then
  echo 'FAIL: accepted iOS 16 deployment stamp' >&2
  exit 1
fi
echo "$IOS_MIN_VERSION" > "$TEST_DIR/.ios-deployment-target"
ios_require_target_stamp "$TEST_DIR"
echo 'PASS: iOS deployment metadata and cache stamp validation'
