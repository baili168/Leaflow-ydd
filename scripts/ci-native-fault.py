#!/usr/bin/env python3
"""Bounded LLDB rerun after a failed simulator smoke test; never a pass verdict.

The first launch's output and fatal reports must already have been saved. This
separate process stops before HotSpot's signal reporter consumes the original
Darwin fault, preserving a native caller even when the faulting PC is null.
"""
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time


def bounded_run(argv, timeout, output):
    process = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=output,
                               stderr=subprocess.STDOUT, start_new_session=True)
    try:
        return process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        output.write('\nDiagnostic timed out; retaining partial LLDB output.\n')
        output.flush()
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
        return 124


def capture(udid, bundle, directory, pass_number):
    directory = Path(directory).resolve()
    prefix = directory / f'lldb-{pass_number}'
    deadline = time.monotonic() + 60
    command_file = prefix.with_suffix('.commands')
    command_file.write_text('\n'.join([
        'process status',
        'thread list',
        'thread backtrace all',
        'image list -o -f',
        'frame select 0',
        'register read --all',
        'memory read -f x -s 8 -c 32 $rsp',
        'image lookup -a `*(unsigned long long *)$rsp`',
        'image lookup -a `(*(unsigned long long *)$rsp)-1`',
        # SP contains a caller return address only for certain x86_64 faults.
        # A normal HotSpot probe may also stop here: inspect the stop reason/PC.
    ]) + '\n', encoding='utf-8')
    with prefix.with_suffix('.log').open('w', encoding='utf-8', buffering=1) as output:
        output.write('Diagnostic-only relaunch; the original smoke result remains FAILED.\n')
        launch_file = directory / f'lldb-launch-{pass_number}.log'
        with launch_file.open('w', encoding='utf-8', buffering=1) as launch_output:
            rc = bounded_run([
                'xcrun', 'simctl', 'launch', '--terminate-running-process', '--wait-for-debugger',
                f'--stdout={directory / f"lldb-out-{pass_number}.log"}',
                f'--stderr={directory / f"lldb-err-{pass_number}.log"}', udid, bundle,
            ], 12, launch_output)
        launch_text = launch_file.read_text(encoding='utf-8', errors='replace')
        output.write(launch_text)
        match = re.search(r'^' + re.escape(bundle) + r':\s*(\d+)\s*$', launch_text, re.M)
        if rc != 0 or not match:
            output.write(f'Unable to relaunch for debugger (exit {rc}); no native stack captured.\n')
            return
        diag_pid = match[1]
        output.write(f'Independent diagnostic PID: {diag_pid}\n')
        argv = [
            'xcrun', 'lldb', '--no-lldbinit', '--batch',
            '-O', 'settings clear platform.plugin.darwin.ignored-exceptions',
            '-p', diag_pid,
            '-o', 'process handle -s true -n true -p true SIGSEGV SIGBUS SIGABRT',
            '-o', 'continue',
            # --source-on-crash runs even if a crash stops the normal batch list.
            '-k', f'command source -e false "{command_file}"',
        ]
        output.flush()
        rc = bounded_run(argv, max(1, deadline - time.monotonic()), output)
        output.write(f'LLDB diagnostic exit: {rc}\n')


if __name__ == '__main__':
    udid, bundle, directory, pass_number = sys.argv[1:]
    try:
        capture(udid, bundle, directory, pass_number)
    finally:
        try:
            subprocess.run(['xcrun', 'simctl', 'terminate', udid, bundle], timeout=8,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.TimeoutExpired):
            pass
