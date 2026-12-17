#!/usr/bin/env python3
"""Run real BookSource JSON decoding in isolated macOS Swift processes.

Fixed source (all cases must decode without crashing)::

    python3 scripts/test_book_source_numbers.py

Unfixed source (controls must pass; each overflow must be an integer trap)::

    python3 scripts/test_book_source_numbers.py --expect-trap

The compiler receives the production BookSource.swift unchanged, not a copy of
its parsing helpers. Only the unused persistence dependency and warning logger
are stubbed by the Swift harness. No Xcode project, simulator, device, app data,
or UI test is involved. A model-only PASS does not mean an iOS/UI PASS or prove
the cause of a user's crash. Binaries and per-process logs stay in a unique
build/book-source-numbers-* directory for inspection.

Requires macOS with a Swift 6 toolchain supporting the production source's
nonisolated types. On Windows, Python syntax checks are possible, but this runner
deliberately fails rather than reporting an unexecuted Swift test as passed.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import os
from pathlib import Path
import platform
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
MODEL = ROOT / "Leaflow/ReadMain/Models/BookSource.swift"
HARNESS = ROOT / "tests/BookSourceNumbers/main.swift"
INTEGER_TRAP = re.compile(
    r"Fatal error: Double value cannot be converted to (?:Int64|Int)\b"
)


@dataclass(frozen=True)
class Result:
    returncode: int | None
    stdout: str
    stderr: str
    timed_out: bool = False


def disable_core_dumps() -> None:
    # Runs in the macOS child only. Expected Swift traps must not create cores.
    import resource

    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


def as_text(value: str | bytes | None) -> str:
    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace")
    return value or ""


def run_bounded(argv: list[str], timeout: float, directory: Path, log: Path) -> Result:
    env = os.environ.copy()
    env["SWIFT_BACKTRACE"] = "enable=no"
    try:
        process = subprocess.run(
            argv,
            cwd=directory,
            env=env,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            check=False,
            preexec_fn=disable_core_dumps if sys.platform == "darwin" else None,
        )
        result = Result(process.returncode, process.stdout, process.stderr)
    except subprocess.TimeoutExpired as error:
        # subprocess.run kills and reaps its child before raising this exception.
        result = Result(None, as_text(error.stdout), as_text(error.stderr), True)
    log.write_text(
        f"COMMAND: {shlex.join(argv)}\n"
        f"RETURN CODE: {result.returncode}\nTIMED OUT: {result.timed_out}\n"
        f"--- stdout ---\n{result.stdout}\n--- stderr ---\n{result.stderr}\n",
        encoding="utf-8",
    )
    return result


def require_success(result: Result, phase: str, log: Path) -> bool:
    if not result.timed_out and result.returncode == 0:
        return True
    reason = "TIMEOUT" if result.timed_out else f"exit={result.returncode}"
    print(f"MODEL-ONLY FAIL {phase}: {reason}; log={log}", file=sys.stderr)
    print(result.stdout + result.stderr, file=sys.stderr)
    return False


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--expect-trap", action="store_true",
        help="baseline mode: require each overflow case to terminate with a Swift integer-conversion trap",
    )
    parser.add_argument("--case", action="append", default=[], metavar="NAME", help="run a named case (repeatable)")
    parser.add_argument("--list-cases", action="store_true", help="compile the real model, then list the Swift case catalogue")
    parser.add_argument("--swiftc", help="Swift compiler path (default: swiftc on PATH)")
    parser.add_argument("--timeout", type=float, default=10, help="per-case timeout in seconds (default: 10)")
    parser.add_argument("--compile-timeout", type=float, default=120, help="Swift compilation timeout in seconds (default: 120)")
    args = parser.parse_args()
    if args.timeout <= 0 or args.compile_timeout <= 0:
        parser.error("timeouts must be positive")
    if sys.platform != "darwin":
        print("MODEL-ONLY NOT RUN: macOS/Swift host required; no Swift or iOS/UI pass claimed.", file=sys.stderr)
        return 2
    swiftc = args.swiftc or shutil.which("swiftc")
    if not swiftc:
        print("MODEL-ONLY NOT RUN: swiftc not found; select a Swift 6 toolchain.", file=sys.stderr)
        return 2
    for path in (MODEL, HARNESS):
        if not path.is_file():
            print(f"MODEL-ONLY NOT RUN: missing input {path}", file=sys.stderr)
            return 2

    build_parent = ROOT / "build"
    build_parent.mkdir(exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="book-source-numbers-", dir=build_parent))
    binary = directory / "BookSourceNumbersFoundationHost"
    print("MODEL-ONLY: real BookSource.swift + Foundation host; NOT iOS/UI validation.", flush=True)
    print(f"MODEL-ONLY artifacts: {directory}", flush=True)
    version = run_bounded([swiftc, "--version"], args.compile_timeout, directory, directory / "swift-version.log")
    if not require_success(version, "Swift version", directory / "swift-version.log"):
        return 2
    print(version.stdout.strip(), flush=True)
    # JSONSerialization.json5Allowed in production requires macOS 12+. Do not
    # remove availability checks or rewrite the source to make host builds pass.
    machine = {"aarch64": "arm64"}.get(platform.machine(), platform.machine())
    compile_log = directory / "compile.log"
    compiled = run_bounded(
        [swiftc, "-swift-version", "6", "-parse-as-library", "-Onone", "-g",
         "-module-name", "BookSourceNumbersFoundationHost",
         "-target", f"{machine}-apple-macosx12.0", str(MODEL), str(HARNESS), "-o", str(binary)],
        args.compile_timeout, directory, compile_log,
    )
    if not require_success(compiled, "compile unchanged production model", compile_log):
        return 2

    catalogue_log = directory / "catalogue.log"
    catalogue = run_bounded([str(binary), "--list-cases"], args.timeout, directory, catalogue_log)
    if not require_success(catalogue, "case catalogue", catalogue_log):
        return 2
    cases: dict[str, bool] = {}
    for row in catalogue.stdout.splitlines():
        columns = row.split("\t")
        if (len(columns) != 2 or not re.fullmatch(r"[A-Za-z0-9-]+", columns[0])
                or columns[1] not in ("control", "overflow") or columns[0] in cases):
            print(f"MODEL-ONLY FAIL invalid case catalogue row: {row!r}", file=sys.stderr)
            return 2
        cases[columns[0]] = columns[1] == "overflow"
    if not cases or not any(cases.values()) or all(cases.values()):
        print("MODEL-ONLY FAIL catalogue must contain controls and overflow cases", file=sys.stderr)
        return 2
    if args.list_cases:
        print(catalogue.stdout, end="")
        return 0
    unknown = set(args.case) - cases.keys()
    if unknown:
        print(f"MODEL-ONLY FAIL unknown cases: {', '.join(sorted(unknown))}", file=sys.stderr)
        return 2
    selected = [(name, overflow) for name, overflow in cases.items() if not args.case or name in args.case]
    if args.expect_trap and not any(overflow for _, overflow in selected):
        print("MODEL-ONLY FAIL --expect-trap needs at least one overflow case", file=sys.stderr)
        return 2

    failures = 0
    trap_count = 0
    fatal_signals = {signal.SIGILL, signal.SIGABRT, signal.SIGTRAP}
    for name, overflow in selected:
        log = directory / f"{name}.log"
        result = run_bounded([str(binary), name], args.timeout, directory, log)
        if args.expect_trap and overflow:
            # An assertion, decoder throw, timeout, or unrelated crash is not
            # evidence that the production floating-point conversion trapped.
            signalled = result.returncode is not None and result.returncode < 0 and -result.returncode in fatal_signals
            passed = (
                not result.timed_out and signalled
                and f"MODEL-ONLY BEGIN {name}\n" in result.stdout
                and INTEGER_TRAP.search(result.stderr) is not None
            )
            if passed:
                trap_count += 1
                print(f"MODEL-ONLY EXPECTED-TRAP {name}: signal={-result.returncode}", flush=True)
            else:
                failures += 1
                print(f"MODEL-ONLY FAIL expected integer trap: {name}; exit={result.returncode}; timeout={result.timed_out}; log={log}", flush=True)
        else:
            passed = (
                not result.timed_out and result.returncode == 0
                and f"MODEL-ONLY PASS {name}\n" in result.stdout
            )
            if passed:
                print(f"MODEL-ONLY PASS {name}", flush=True)
            else:
                failures += 1
                print(f"MODEL-ONLY FAIL {name}: exit={result.returncode}; timeout={result.timed_out}; log={log}", flush=True)

    mode = "baseline-traps" if args.expect_trap else "safe-decoding"
    print(
        f"MODEL-ONLY {'PASS' if failures == 0 else 'FAIL'} mode={mode} "
        f"cases={len(selected)} expectedTraps={trap_count} failures={failures}; "
        "NOT iOS/UI validation; does not establish the user's crash root cause.",
        flush=True,
    )
    return 1 if failures else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except OSError as error:
        print(f"MODEL-ONLY FAIL host/tool error: {error}", file=sys.stderr)
        sys.exit(2)
