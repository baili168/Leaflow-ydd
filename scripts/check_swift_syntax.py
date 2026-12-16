#!/usr/bin/env python3
"""Optional tree-sitter Swift syntax scan; this does not replace an Xcode build.

python -m pip install --target .venv/compat-parser tree-sitter tree-sitter-swift
python scripts/check_swift_syntax.py
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / ".venv/compat-parser"))
from tree_sitter import Language, Parser
import tree_sitter_swift


def main():
    parser = Parser(Language(tree_sitter_swift.language()))
    errors = []
    for path in sorted((ROOT / "Leaflow").rglob("*.swift")):
        source = path.read_bytes().replace(b"\r\n", b"\n")
        tree = parser.parse(source)
        pending = [tree.root_node]
        while pending:
            node = pending.pop()
            # This grammar emits a missing `!` for the valid Void value in yield(()).
            if node.is_missing and node.type == "!" and b"continuation.yield(())" in source.splitlines()[node.start_point.row]:
                continue
            if node.type == "ERROR" or node.is_missing:
                row, col = node.start_point
                excerpt = source[node.start_byte:min(node.end_byte, node.start_byte + 100)].decode("utf-8", errors="replace")
                errors.append(f"{path.relative_to(ROOT).as_posix()}:{row + 1}:{col + 1}: {node.type}: {excerpt!r}")
            else:
                pending.extend(reversed(node.children))
    print("\n".join(errors) if errors else "Swift tree-sitter syntax scan passed (not a compiler/type/availability check).")
    return bool(errors)


if __name__ == "__main__":
    sys.exit(main())
