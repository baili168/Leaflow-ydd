#!/usr/bin/env bash
set -euo pipefail

# Check the actual ObjC interface before spending time building the embedded VM.
# Only the later Xcode build links and embeds the real, device-built framework.
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/leaflow-check.XXXXXX")"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
flags=(-sdk "$sdk" -target arm64-apple-ios15.0 -parse-as-library)
cp LegadoJvmEngine/objc/LegadoEngine.h "$work/"
printf 'module LegadoCoreEngine { header "LegadoEngine.h" export * }\n' > "$work/module.modulemap"
pin=$(python3 -c 'import json; print(next(p["state"]["revision"] for p in json.load(open("Leaflow.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"))["pins"] if p["identity"] == "zipfoundation"))')
mkdir "$work/zip"
curl -fsSL --retry 3 "https://codeload.github.com/weichsel/ZIPFoundation/tar.gz/$pin" | tar -xz -C "$work/zip" --strip-components 1
xcrun swiftc "${flags[@]}" -swift-version 5 -module-name ZIPFoundation -emit-module \
  -emit-module-path "$work/ZIPFoundation.swiftmodule" "$work"/zip/Sources/ZIPFoundation/*.swift
sources=()
while IFS= read -r -d '' file; do sources+=("$file"); done < <(find Leaflow -type f -name '*.swift' -print0)
xcrun swiftc "${flags[@]}" -typecheck -whole-module-optimization -module-name Leaflow -swift-version 6 \
  -I "$work" -default-isolation MainActor -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -enable-upcoming-feature InferIsolatedConformances -enable-upcoming-feature MemberImportVisibility \
  -import-objc-header Leaflow/Leaflow-Bridging-Header.h -D RELEASE "${sources[@]}"
