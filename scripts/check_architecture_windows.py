#!/usr/bin/env python3
"""Run the existing architecture gate with repository-style paths on Windows."""
import os
from pathlib import Path
import runpy

original_relpath = os.path.relpath


def repository_relpath(*args, **kwargs):
    return original_relpath(*args, **kwargs).replace("\\", "/")


if __name__ == "__main__":
    os.path.relpath = repository_relpath
    runpy.run_path(str(Path(__file__).with_name("check_architecture_boundaries.py")), run_name="__main__")
