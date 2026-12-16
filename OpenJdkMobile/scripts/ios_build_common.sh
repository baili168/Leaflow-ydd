#!/usr/bin/env bash
# Shared deployment contract for libffi, OpenJDK, the framework, and the PoC.
IOS_MIN_VERSION="15.0"

ios_require_target_stamp() {
  local build_dir="$1"
  if [ ! -f "$build_dir/.ios-deployment-target" ] ||
     [ "$(cat "$build_dir/.ios-deployment-target")" != "$IOS_MIN_VERSION" ]; then
    echo "ERROR: Unverified iOS build at $build_dir. Rebuild with setup_toolchain.sh and build_openjdk_ios.sh before packaging/running." >&2
    return 1
  fi
}

# Inspect archive members as well as final Mach-O images: lowering the final
# link target does not lower the deployment target of prebuilt object files.
ios_verify_macho() {
  local binary="$1"
  local arch="$2"
  local platform="$3" # LC_BUILD_VERSION: 2 = iOS, 7 = iOS Simulator
  local load_commands
  if [ ! -f "$binary" ]; then
    echo "ERROR: Missing iOS binary: $binary" >&2
    return 1
  fi
  xcrun lipo "$binary" -verify_arch "$arch" || return 1
  load_commands="$(xcrun otool -l "$binary")" || return 1
  if ! printf '%s\n' "$load_commands" | awk -v limit="$IOS_MIN_VERSION" -v expected="$platform" '
    function newer(value, ceiling, a, b, i) {
      if (value !~ /^[0-9]+([.][0-9]+)*$/ || split(value, a, ".") > 3) return 1
      split(ceiling, b, ".")
      for (i = 1; i <= 3; i++) {
        if ((a[i] + 0) > (b[i] + 0)) return 1
        if ((a[i] + 0) < (b[i] + 0)) return 0
      }
      return 0
    }
    $1 == "cmd" { cmd = $2; platform_seen = 0 }
    cmd == "LC_BUILD_VERSION" && $1 == "platform" {
      platform_seen = 1
      if ($2 != expected && !(expected == 2 && $2 == "IOS") && !(expected == 7 && $2 == "IOSSIMULATOR")) bad = 1
    }
    cmd == "LC_BUILD_VERSION" && $1 == "minos" {
      seen++; if (!platform_seen || newer($2, limit)) bad = 1
    }
    cmd == "LC_VERSION_MIN_IPHONEOS" && $1 == "version" {
      seen++; if (newer($2, limit)) bad = 1
    }
    $1 == "cmd" && $2 ~ /^LC_VERSION_MIN_/ && $2 != "LC_VERSION_MIN_IPHONEOS" { bad = 1 }
    END { exit (!seen || bad) }
  '; then
    echo "ERROR: $binary has incompatible/unknown Mach-O deployment metadata (requires iOS <= $IOS_MIN_VERSION, platform $platform). Rebuild native dependencies." >&2
    return 1
  fi
}
