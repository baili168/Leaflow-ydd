#!/usr/bin/env python3
"""Record and validate the actual iOS 15 UI-runner binaries, not just app settings."""
from pathlib import Path
import json
import struct
import sys


def inspect_products(products):
    products = Path(products)
    runners = list(products.glob('LeaflowUITests-Runner.app'))
    if len(runners) != 1:
        raise ValueError('Expected a built Leaflow UI test runner application')
    records = []
    for path in sorted(runners[0].rglob('*')):
        if not path.is_file():
            continue
        with path.open('rb') as file:
            if file.read(4) != b'\xcf\xfa\xed\xfe':
                continue
            file.seek(0)
            data = file.read()
        _, cpu, _, _, count, commands, _, _ = struct.unpack_from('<8I', data)
        cursor = 32
        record = {'file': str(path), 'cpu': hex(cpu)}
        for _ in range(count):
            command, size = struct.unpack_from('<2I', data, cursor)
            if size < 8 or cursor + size > 32 + commands:
                raise ValueError('Malformed load commands: ' + str(path))
            if command == 0x32:
                platform, minimum, _ = struct.unpack_from('<3I', data, cursor + 8)
                record.update(platform=platform, minimum=[minimum >> 16, (minimum >> 8) & 255, minimum & 255])
            elif command == 0x25:
                minimum, _ = struct.unpack_from('<2I', data, cursor + 8)
                record.update(platform='legacy-simulator', minimum=[minimum >> 16, (minimum >> 8) & 255, minimum & 255])
            cursor += size
        if cpu != 0x1000007 or record.get('platform') not in (7, 'legacy-simulator'):
            raise ValueError('Not an x86_64 simulator test image: ' + str(record))
        if record.get('minimum', [99]) > [15, 2, 0]:
            raise ValueError('Test-runner dependency cannot run on iOS 15.2: ' + str(record))
        records.append(record)
    if not any('LeaflowUITests.xctest/' in r['file'] for r in records):
        raise ValueError('UI runner has no actual test-bundle executable')
    return records


if __name__ == '__main__':
    records = inspect_products(sys.argv[1])
    report = json.dumps(records, indent=2)
    Path(sys.argv[2]).write_text(report + '\n', encoding='utf-8')
    print(report)
