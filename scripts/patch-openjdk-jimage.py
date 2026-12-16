#!/usr/bin/env python3
"""Resolve libzip directly when libjimage is embedded in a Darwin framework.

Darwin's dlopen(NULL, RTLD_FIRST) handle searches only the main executable.
HotSpot's static ZipLibrary returns that handle, while ZIP_InflateFully lives
inside LegadoCoreEngine.framework. Direct linkage avoids a null indirect call
when the first compressed boot class is read. Dynamic builds are unchanged.
"""
from pathlib import Path
import sys

DECLARATION_ANCHOR = """typedef jboolean (*ZipInflateFully_t)(void *inBuf, jlong inLen,
                                      void *outBuf, jlong outLen, char **pmsg);"""
DECLARATION = """#if defined(STATIC_BUILD) && defined(__APPLE__)
// Same C ABI as libzip/zip_util.h; this function does not use JNICALL.
extern "C" JNIEXPORT jboolean ZIP_InflateFully(void*, jlong, void*, jlong, char**);
#endif

""" + DECLARATION_ANCHOR
LOOKUP = '        ZipInflateFully = (ZipInflateFully_t) findEntry("ZIP_InflateFully");'
DIRECT = """#if defined(STATIC_BUILD) && defined(__APPLE__)
        // LF_STATIC_JIMAGE_ZIP: the inflater is in this framework, not the executable.
        ZipInflateFully = &ZIP_InflateFully;
#else
""" + LOOKUP + "\n#endif"


def patch(source):
    if "LF_STATIC_JIMAGE_ZIP" in source:
        if DECLARATION not in source or DIRECT not in source:
            raise ValueError("Incomplete Darwin libjimage/libzip patch")
        return source
    if source.count(DECLARATION_ANCHOR) != 1 or source.count(LOOKUP) != 1:
        raise ValueError("Pinned libjimage source no longer matches the reviewed inflater lookup")
    return source.replace(DECLARATION_ANCHOR, DECLARATION, 1).replace(LOOKUP, DIRECT, 1)


if __name__ == "__main__":
    target = Path(sys.argv[1])
    original = target.read_text(encoding="utf-8")
    replacement = patch(original)
    if replacement != original:
        target.write_text(replacement, encoding="utf-8")
    print("Verified direct static Darwin libjimage inflater binding:", target)
