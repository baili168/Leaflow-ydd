#!/usr/bin/env python3
"""Parse the embedded VM's logging options with the actual build JDK first."""
from pathlib import Path
import re
import subprocess
import sys

source = Path('LegadoJvmEngine/objc/LegadoEngine.mm').read_text(encoding='utf-8')
options = re.findall(r'"(-Xlog:[^"\n]+)"', source)
if len(options) != 1:
    raise SystemExit('Expected one explicit embedded JVM logging configuration')
subprocess.run([sys.argv[1], *options, '-version'], check=True)
print('Embedded JVM logging options accepted:', options[0])
