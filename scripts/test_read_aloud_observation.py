#!/usr/bin/env python3
"""Compile and run the macOS Combine observation regression for read-aloud preferences."""

from __future__ import annotations

import argparse
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


WORKSPACE_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SOURCE = (
    WORKSPACE_ROOT
    / "Leaflow"
    / "ReadMain"
    / "Services"
    / "ReadAloud"
    / "ReadAloudPreferences.swift"
)
TEST_SOURCE = WORKSPACE_ROOT / "tests" / "ReadAloudObservation" / "main.swift"
OUTPUT_PARENT = WORKSPACE_ROOT / "build"


def decode_output(value: str | bytes | None) -> str:
    if value is None:
        return ""
    if isinstance(value, bytes):
        return value.decode("utf-8", errors="replace")
    return value


def write_process_log(
    path: Path,
    command: list[str],
    returncode: int | None,
    stdout: str | bytes | None,
    stderr: str | bytes | None,
    timed_out: bool = False,
) -> str:
    output = decode_output(stdout)
    error = decode_output(stderr)
    status = "TIMEOUT" if timed_out else f"exit code {returncode}"
    content = (
        f"$ {shlex.join(command)}\n"
        f"status: {status}\n"
        f"--- stdout ---\n{output}"
        f"--- stderr ---\n{error}"
    )
    path.write_text(content, encoding="utf-8")
    return output + error


def print_excerpt(label: str, text: str, max_chars: int = 8_000) -> None:
    if not text.strip():
        return
    print(f"{label} output (limited excerpt):")
    if len(text) <= max_chars:
        print(text.rstrip())
        return
    print(text[:max_chars].rstrip())
    print(f"... truncated {len(text) - max_chars} characters; full output is in the log.")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Build the actual ReadAloudPreferences.swift with the host Combine framework "
            "and verify its observation behavior."
        )
    )
    parser.add_argument(
        "--source",
        type=Path,
        default=DEFAULT_SOURCE,
        help="ReadAloudPreferences.swift to compile (default: the production source in this workspace).",
    )
    parser.add_argument(
        "--expect-missing-notification",
        action="store_true",
        help=(
            "Assert the selected source still updates its @Published projection while the real "
            "objectWillChange publisher emits no notification; intended for a known-unfixed baseline."
        ),
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    source = args.source.resolve()

    try:
        OUTPUT_PARENT.mkdir(parents=True, exist_ok=True)
        output_dir = Path(tempfile.mkdtemp(prefix="read-aloud-observation-", dir=OUTPUT_PARENT))
    except OSError as error:
        print(f"ERROR: cannot create observation output directory under {OUTPUT_PARENT}: {error}", file=sys.stderr)
        return 2

    if sys.platform != "darwin":
        message = (
            "ERROR: this regression requires macOS Apple Combine and AVFoundation; "
            f"current platform is {sys.platform}. No pass is reported."
        )
        (output_dir / "platform.log").write_text(message + "\n", encoding="utf-8")
        print(message, file=sys.stderr)
        print(f"Log: {output_dir / 'platform.log'}", file=sys.stderr)
        return 2

    swiftc = shutil.which("swiftc")
    if swiftc is None:
        message = "ERROR: swiftc was not found on this macOS host."
        (output_dir / "environment.log").write_text(message + "\n", encoding="utf-8")
        print(message, file=sys.stderr)
        print(f"Log: {output_dir / 'environment.log'}", file=sys.stderr)
        return 2

    if not source.is_file():
        message = f"ERROR: production source does not exist: {source}"
        (output_dir / "environment.log").write_text(message + "\n", encoding="utf-8")
        print(message, file=sys.stderr)
        print(f"Log: {output_dir / 'environment.log'}", file=sys.stderr)
        return 2
    if not TEST_SOURCE.is_file():
        message = f"ERROR: Swift regression source does not exist: {TEST_SOURCE}"
        (output_dir / "environment.log").write_text(message + "\n", encoding="utf-8")
        print(message, file=sys.stderr)
        print(f"Log: {output_dir / 'environment.log'}", file=sys.stderr)
        return 2

    executable = output_dir / "ReadAloudObservation"
    compile_command = [
        swiftc,
        "-swift-version",
        "6",
        "-parse-as-library",
        str(source),
        str(TEST_SOURCE),
        "-o",
        str(executable),
    ]
    compile_log = output_dir / "compile.log"
    try:
        compile_result = subprocess.run(
            compile_command,
            cwd=WORKSPACE_ROOT,
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
        compile_output = write_process_log(
            compile_log,
            compile_command,
            compile_result.returncode,
            compile_result.stdout,
            compile_result.stderr,
        )
    except subprocess.TimeoutExpired as error:
        compile_output = write_process_log(
            compile_log,
            compile_command,
            None,
            error.stdout,
            error.stderr,
            timed_out=True,
        )
        print("ERROR: swiftc exceeded the 120-second compile timeout.", file=sys.stderr)
        print_excerpt("compile", compile_output)
        print(f"Log: {compile_log}", file=sys.stderr)
        return 1
    except OSError as error:
        message = f"ERROR: could not launch swiftc: {error}"
        compile_log.write_text(message + "\n", encoding="utf-8")
        print(message, file=sys.stderr)
        print(f"Log: {compile_log}", file=sys.stderr)
        return 1

    if compile_result.returncode != 0:
        print(f"ERROR: Swift compile failed with exit code {compile_result.returncode}.", file=sys.stderr)
        print_excerpt("compile", compile_output)
        print(f"Log: {compile_log}", file=sys.stderr)
        return 1

    print(f"compile: PASS ({executable})")
    if compile_output.strip():
        print_excerpt("compile", compile_output, max_chars=2_000)

    run_command = [str(executable)]
    if args.expect_missing_notification:
        run_command.append("--expect-missing-notification")
    run_log = output_dir / "run.log"
    try:
        run_result = subprocess.run(
            run_command,
            cwd=WORKSPACE_ROOT,
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        run_output = write_process_log(
            run_log,
            run_command,
            run_result.returncode,
            run_result.stdout,
            run_result.stderr,
        )
    except subprocess.TimeoutExpired as error:
        run_output = write_process_log(
            run_log,
            run_command,
            None,
            error.stdout,
            error.stderr,
            timed_out=True,
        )
        print("ERROR: regression exceeded the 15-second run timeout.", file=sys.stderr)
        print_excerpt("run", run_output)
        print(f"Log: {run_log}", file=sys.stderr)
        return 1
    except OSError as error:
        message = f"ERROR: could not launch the compiled regression: {error}"
        run_log.write_text(message + "\n", encoding="utf-8")
        print(message, file=sys.stderr)
        print(f"Log: {run_log}", file=sys.stderr)
        return 1

    print_excerpt("run", run_output, max_chars=8_000)
    if run_result.returncode != 0:
        print(f"ERROR: regression failed with exit code {run_result.returncode}.", file=sys.stderr)
        print(f"Log: {run_log}", file=sys.stderr)
        return 1

    print(f"run: PASS (log: {run_log})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
