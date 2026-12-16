#!/usr/bin/env python3
"""Add Darwin program-counter access to the pinned OpenJDK Zero port."""
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text(encoding="utf-8")
old = """address os::Posix::ucontext_get_pc(const ucontext_t* uc) {
  ShouldNotCallThis();
  return nullptr;
}"""
new = """#ifdef __APPLE__
#if __DARWIN_UNIX03 && (MAC_OS_X_VERSION_MAX_ALLOWED >= MAC_OS_X_VERSION_10_5)
#define LF_DARWIN_UC(s, m) __ ## s.__ ## m
#else
#define LF_DARWIN_UC(s, m) s ## . ## m
#endif
#endif

address os::Posix::ucontext_get_pc(const ucontext_t* uc) {
#if defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
  return (address)uc->uc_mcontext->LF_DARWIN_UC(ss, pc);
#elif defined(__APPLE__) && defined(__x86_64__)
  return (address)uc->uc_mcontext->LF_DARWIN_UC(ss, rip);
#else
  ShouldNotCallThis();
  return nullptr;
#endif
}"""

if "LF_DARWIN_UC(ss, pc)" in source and "LF_DARWIN_UC(ss, rip)" in source:
    print(f"Darwin Zero signal-context fix already applied to {path}")
elif old in source:
    path.write_text(source.replace(old, new, 1), encoding="utf-8")
    assert "LF_DARWIN_UC(ss, pc)" in path.read_text(encoding="utf-8")
    print(f"Applied Darwin Zero signal-context fix to {path}")
else:
    raise SystemExit(f"Pinned OpenJDK source did not match expected Zero implementation: {path}")
