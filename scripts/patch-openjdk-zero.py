#!/usr/bin/env python3
"""Make pinned OpenJDK Zero signal handling and fatal reporting Darwin-aware."""
from pathlib import Path
import sys

path = Path(sys.argv[1])
source = path.read_text(encoding="utf-8")

old_pc = """address os::Posix::ucontext_get_pc(const ucontext_t* uc) {
  ShouldNotCallThis();
  return nullptr;
}"""
new_pc = """#ifdef __APPLE__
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
}

static intptr_t* lf_ucontext_sp(const ucontext_t* uc) {
#if defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
  return uc == nullptr ? nullptr : (intptr_t*)uc->uc_mcontext->LF_DARWIN_UC(ss, sp);
#elif defined(__APPLE__) && defined(__x86_64__)
  return uc == nullptr ? nullptr : (intptr_t*)uc->uc_mcontext->LF_DARWIN_UC(ss, rsp);
#else
  return nullptr;
#endif
}

static intptr_t* lf_ucontext_fp(const ucontext_t* uc) {
#if defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
  return uc == nullptr ? nullptr : (intptr_t*)uc->uc_mcontext->LF_DARWIN_UC(ss, fp);
#elif defined(__APPLE__) && defined(__x86_64__)
  return uc == nullptr ? nullptr : (intptr_t*)uc->uc_mcontext->LF_DARWIN_UC(ss, rbp);
#else
  return nullptr;
#endif
}"""

old_fetch = """address os::fetch_frame_from_context(const void* ucVoid,
                                     intptr_t** ret_sp,
                                     intptr_t** ret_fp) {
  ShouldNotCallThis();
  return nullptr;
}

frame os::fetch_frame_from_context(const void* ucVoid) {
  ShouldNotCallThis();
  return frame();
}"""
new_fetch = """address os::fetch_frame_from_context(const void* ucVoid,
                                     intptr_t** ret_sp,
                                     intptr_t** ret_fp) {
  const ucontext_t* uc = (const ucontext_t*)ucVoid;
  intptr_t* sp = lf_ucontext_sp(uc);
  if (ret_sp) *ret_sp = sp;
  if (ret_fp) *ret_fp = nullptr;
  // Bounded diagnostic frame: Zero has no Darwin native unwinder. Preserve only the verifiable PC/SP;
  // a null FP stops the generic walker instead of following a fabricated chain.
  return uc == nullptr ? nullptr : os::Posix::ucontext_get_pc(uc);
}

frame os::fetch_frame_from_context(const void* ucVoid) {
  intptr_t* sp = nullptr;
  os::fetch_frame_from_context(ucVoid, &sp, nullptr);
  // Keep PC null so native frame walking stops safely at this boundary.
  frame result;
  if (sp != nullptr) result.set_sp(sp);
  return result;
}"""

old_print = """void os::print_context(outputStream* st, const void* context) {
  ShouldNotCallThis();
}

void os::print_register_info(outputStream *st, const void *context, int& continuation) {
  ShouldNotCallThis();
}"""
new_print = """void os::print_context(outputStream* st, const void* context) {
  const ucontext_t* uc = (const ucontext_t*)context;
  if (uc == nullptr) {
    st->print_cr("Darwin Zero context: unavailable");
    return;
  }
#if defined(__APPLE__) && defined(__x86_64__)
  const auto* state = &uc->uc_mcontext->LF_DARWIN_UC(ss, rax);
  st->print_cr("Darwin Zero x86_64 pc=%p sp=%p fp=%p rax=%llx rbx=%llx rcx=%llx rdx=%llx rdi=%llx rsi=%llx r8=%llx r9=%llx r10=%llx r11=%llx r12=%llx r13=%llx r14=%llx r15=%llx flags=%llx",
               (void*)os::Posix::ucontext_get_pc(uc), (void*)lf_ucontext_sp(uc),
               (void*)lf_ucontext_fp(uc), state[0], state[1], state[2], state[3],
               state[4], state[5], state[8], state[9], state[10], state[11],
               state[12], state[13], state[14], state[15], state[17]);
#elif defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
  const auto* state = &uc->uc_mcontext->LF_DARWIN_UC(ss, x[0]);
  st->print_cr("Darwin Zero arm64 pc=%p sp=%p fp=%p lr=%p x0=%llx x1=%llx x2=%llx x3=%llx x4=%llx x5=%llx x6=%llx x7=%llx",
               (void*)os::Posix::ucontext_get_pc(uc), (void*)lf_ucontext_sp(uc),
               (void*)lf_ucontext_fp(uc), (void*)uc->uc_mcontext->LF_DARWIN_UC(ss, lr),
               state[0], state[1], state[2], state[3], state[4], state[5], state[6], state[7]);
#else
  st->print_cr("Darwin Zero context pc=%p sp=%p fp=%p",
               (void*)os::Posix::ucontext_get_pc(uc),
               (void*)lf_ucontext_sp(uc), (void*)lf_ucontext_fp(uc));
#endif
}

void os::print_register_info(outputStream *st, const void *context, int& continuation) {
  st->print_cr("Darwin Zero register mapping unavailable");
  continuation = 0;
}"""

old_set_pc = """void os::Posix::ucontext_set_pc(ucontext_t * uc, address pc) {
  ShouldNotCallThis();
}"""
new_set_pc = """void os::Posix::ucontext_set_pc(ucontext_t * uc, address pc) {
#if defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__))
  uc->uc_mcontext->LF_DARWIN_UC(ss, pc) = (unsigned long long)pc;
#elif defined(__APPLE__) && defined(__x86_64__)
  uc->uc_mcontext->LF_DARWIN_UC(ss, rip) = (unsigned long long)pc;
#else
  ShouldNotCallThis();
#endif
}"""

changes = []
if "LF_DARWIN_UC(ss, pc)" not in source:
    if old_pc not in source:
        raise SystemExit(f"Pinned OpenJDK PC implementation did not match: {path}")
    source = source.replace(old_pc, new_pc, 1)
    changes.append("Darwin PC/SP/FP accessors")
if "address os::fetch_frame_from_context" in source and "Bounded diagnostic frame:" not in source:
    if old_fetch not in source:
        raise SystemExit(f"Pinned OpenJDK frame implementation did not match: {path}")
    source = source.replace(old_fetch, new_fetch, 1)
    changes.append("bounded diagnostic frame")
if "void os::Posix::ucontext_set_pc" in source and "uc->uc_mcontext->LF_DARWIN_UC(ss, rip) =" not in source:
    if old_set_pc not in source:
        raise SystemExit(f"Pinned OpenJDK PC setter did not match: {path}")
    source = source.replace(old_set_pc, new_set_pc, 1)
    changes.append("Darwin PC setter")
if "void os::print_context" in source and "Darwin Zero context:" not in source:
    if old_print not in source:
        raise SystemExit(f"Pinned OpenJDK context printer did not match: {path}")
    source = source.replace(old_print, new_print, 1)
    changes.append("non-recursive context reporter")
if new_fetch not in source or new_print not in source:
    raise SystemExit("Zero fatal-report paths were not fully replaced")
if changes:
    path.write_text(source, encoding="utf-8")
    print(f"Applied {', '.join(changes)} to {path}")
else:
    print(f"Darwin Zero diagnostic patch already applied to {path}")
