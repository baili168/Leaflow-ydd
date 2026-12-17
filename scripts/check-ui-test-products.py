#!/usr/bin/env python3
"""Record and validate the actual iOS 15 UI-runner binaries, not just app settings."""
from pathlib import Path
import json
import os
import struct
import sys


def inspect_products(products):
    products = Path(products)
    runners = list(products.glob('LeaflowUITests-Runner.app'))
    if len(runners) != 1:
        raise ValueError('Expected a built Leaflow UI test runner application')
    records = []
    images = []
    visited_directories = set()
    # Xcode embeds XCTest as framework symlinks; Path.rglob does not recurse
    # through those directories, so walk the resolved tree with loop protection.
    for root, directories, filenames in os.walk(runners[0], followlinks=True):
        resolved = str(Path(root).resolve())
        if resolved in visited_directories:
            directories[:] = []
            continue
        visited_directories.add(resolved)
        for filename in filenames:
            path = Path(root) / filename
            if path.is_file():
                images.append(path)

    for path in sorted(set(images)):
        data = path.read_bytes()
        slices = []
        is_fat_macho = False
        if data[:4] == b'\xcf\xfa\xed\xfe':
            slices.append(data)
        else:
            # Xcode-supplied XCTest dylibs may be universal even when the
            # application and test bundle themselves were thinned to x86_64.
            fat_magic = struct.unpack_from('>I', data)[0] if len(data) >= 8 else 0
            if fat_magic == 0xCAFEBABE:
                is_fat_macho = True
                count = struct.unpack_from('>I', data, 4)[0]
                for index in range(count):
                    cpu, _, offset, size, _ = struct.unpack_from('>IIIII', data, 8 + index * 20)
                    if cpu == 0x01000007:
                        slices.append(data[offset:offset + size])
            elif fat_magic == 0xBEBAFECA:
                is_fat_macho = True
                count = struct.unpack_from('<I', data, 4)[0]
                for index in range(count):
                    cpu, _, offset, size, _ = struct.unpack_from('<IIIII', data, 8 + index * 20)
                    if cpu == 0x01000007:
                        slices.append(data[offset:offset + size])
            elif fat_magic == 0xCAFEBABF:
                is_fat_macho = True
                count = struct.unpack_from('>I', data, 4)[0]
                for index in range(count):
                    cpu, _, offset, size, _, _ = struct.unpack_from('>IIQQII', data, 8 + index * 32)
                    if cpu == 0x01000007:
                        slices.append(data[offset:offset + size])
            elif fat_magic == 0xBFBAFECA:
                is_fat_macho = True
                count = struct.unpack_from('<I', data, 4)[0]
                for index in range(count):
                    cpu, _, offset, size, _, _ = struct.unpack_from('<IIQQII', data, 8 + index * 32)
                    if cpu == 0x01000007:
                        slices.append(data[offset:offset + size])
        if not slices:
            if is_fat_macho:
                raise ValueError('Embedded simulator image has no x86_64 slice: ' + str(path))
            continue
        if len(slices) != 1:
            raise ValueError('Expected one x86_64 slice per simulator image: ' + str(path))
        data = slices[0]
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
    if not any('LeaflowUITests.xctest' in Path(r['file']).parts for r in records):
        raise ValueError('UI runner has no actual test-bundle executable')
    return records


if __name__ == '__main__':
    records = inspect_products(sys.argv[1])
    report = json.dumps(records, indent=2)
    Path(sys.argv[2]).write_text(report + '\n', encoding='utf-8')
    print(report)
