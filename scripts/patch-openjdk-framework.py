#!/usr/bin/env python3
"""Use the owning image for static iOS JDK symbols embedded in a Framework.

Both HotSpot and libjava must agree on that image. An executable-only handle
cannot resolve Framework-owned bootstrap JNI methods or JNI_OnLoad_net/nio.
Normal macOS dynamic builds and non-Apple platforms keep their original paths.
"""
from pathlib import Path
import sys

OS_ORIGINAL = """void* os::get_default_process_handle() {
#ifdef __APPLE__
  // MacOS X needs to use RTLD_FIRST instead of RTLD_LAZY
  // to avoid finding unexpected symbols on second (or later)
  // loads of a library.
  return (void*)::dlopen(nullptr, RTLD_FIRST);
#else
  return (void*)::dlopen(nullptr, RTLD_LAZY);
#endif
}"""
OS_FIXED = OS_ORIGINAL.replace(
    "#ifdef __APPLE__",
    """#if defined(STATIC_BUILD) && defined(__IOS__)
  // LF_IOS_OWNER_IMAGE: static JDK libraries live beside this function.
  Dl_info image = {};
  if (::dladdr(CAST_FROM_FN_PTR(void*, os::get_default_process_handle), &image) == 0 ||
      image.dli_fname == nullptr || image.dli_fname[0] == '\\0') {
    return nullptr;
  }
  // Real ref-counted handle: callers may pair it with an ordinary dlclose.
  // Do not use a global pseudo-handle or silently fall back to the executable.
  return ::dlopen(image.dli_fname, RTLD_LAZY | RTLD_FIRST);
#elif defined(__APPLE__)""", 1)

C_ORIGINAL = """void* getProcessHandle() {
    static void *procHandle = NULL;
    if (procHandle != NULL) {
        return procHandle;
    }
#ifdef __APPLE__
    procHandle = (void*)dlopen(NULL, RTLD_FIRST);
#else
    procHandle = (void*)dlopen(NULL, RTLD_LAZY);
#endif
    return procHandle;
}"""
C_FIXED = C_ORIGINAL.replace(
    "#ifdef __APPLE__",
    """#if defined(STATIC_BUILD) && defined(__IOS__)
    // LF_IOS_OWNER_IMAGE: libjava and built-in JNI libraries share this image.
    Dl_info image = {0};
    if (dladdr((const void*)&getProcessHandle, &image) == 0 ||
        image.dli_fname == NULL || image.dli_fname[0] == '\\0') {
        return NULL;
    }
    procHandle = dlopen(image.dli_fname, RTLD_LAZY | RTLD_FIRST);
#elif defined(__APPLE__)""", 1)


def replace_function(text, before, after):
    if after in text:
        return text
    if text.count(before) != 1:
        raise ValueError('Pinned OpenJDK owner-image function no longer matches reviewed source')
    return text.replace(before, after, 1)


def patch_tree(root):
    targets = [
        (root / 'src/hotspot/os/posix/os_posix.cpp', OS_ORIGINAL, OS_FIXED),
        (root / 'src/java.base/unix/native/libjava/jni_util_md.c', C_ORIGINAL, C_FIXED),
    ]
    # Validate both source files before writing either of them.
    changes = [(path, replace_function(path.read_text(encoding='utf-8'), old, new))
               for path, old, new in targets]
    for path, text in changes:
        path.write_text(text, encoding='utf-8')
        print('Verified static iOS Framework-owned native lookup:', path)


if __name__ == '__main__':
    patch_tree(Path(sys.argv[1]))
