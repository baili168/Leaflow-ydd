#!/usr/bin/env bash
# Reproduce the native lookup boundary used by an embedded static JVM.
set -euo pipefail
[[ $(uname -s) == Darwin ]] || { echo 'Requires Darwin dlopen semantics'; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/leaflow-zip-lookup.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/library.c" <<'C'
#include <dlfcn.h>
#include <zlib.h>
typedef unsigned char jboolean;
typedef long long jlong;
typedef jboolean (*inflater)(void*, jlong, void*, jlong, char**);

// The regression exercises lookup and the ABI, not HotSpot/JNI initialization.
__attribute__((visibility("default")))
jboolean ZIP_InflateFully(void* in, jlong insize, void* out, jlong outsize, char** error) {
    uLongf size = (uLongf)outsize;
    return uncompress(out, &size, in, (uLong)insize) == Z_OK && size == (uLongf)outsize;
}
__attribute__((visibility("default")))
inflater old_lookup(void) {
    void* executable = dlopen(NULL, RTLD_FIRST);
    return (inflater)dlsym(executable, "ZIP_InflateFully");
}
__attribute__((visibility("default")))
inflater linked_lookup(void) { return &ZIP_InflateFully; }
C
cat > "$tmp/main.c" <<'C'
#include <stdio.h>
#include <string.h>
#include <zlib.h>
typedef unsigned char (*inflater)(void*, long long, void*, long long, char**);
extern inflater old_lookup(void);
extern inflater linked_lookup(void);
int main(void) {
    unsigned char zipped[128], output[24] = {0};
    const char input[] = "java/lang/Object";
    uLongf zipped_size = sizeof(zipped);
    if (compress2(zipped, &zipped_size, (const unsigned char*)input, sizeof(input), 6) != Z_OK) return 1;
    if (old_lookup() != NULL) { fputs("Unexpected: executable-only lookup found the framework symbol\n", stderr); return 2; }
    inflater fixed = linked_lookup();
    if (!fixed || !fixed(zipped, zipped_size, output, sizeof(input), NULL) || memcmp(input, output, sizeof(input))) return 3;
    puts("PASS: RTLD_FIRST misses framework inflater; direct C binding decompresses correctly");
    return 0;
}
C
xcrun clang -dynamiclib "$tmp/library.c" -o "$tmp/libInflater.dylib" -lz \
  -install_name @rpath/libInflater.dylib
xcrun clang "$tmp/main.c" -L"$tmp" -lInflater -lz -Wl,-rpath,"$tmp" -o "$tmp/regression"
"$tmp/regression"
