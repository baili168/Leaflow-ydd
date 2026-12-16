"""Fail when the executable requires a Swift WebKit overlay missing on older systems."""
import struct
import sys
from pathlib import Path


def check(data):
    magic, _, _, _, count, command_bytes = struct.unpack_from('<6I', data)
    if magic != 0xfeedfacf:
        raise ValueError('Expected a thin 64-bit Mach-O executable')
    pos = 32
    for _ in range(count):
        command, size = struct.unpack_from('<II', data, pos)
        if size < 8 or pos + size > len(data):
            raise ValueError('Malformed Mach-O load command')
        if command in (0xc, 0x8000001f, 0x80000023):
            offset, = struct.unpack_from('<I', data, pos + 8)
            name = data[pos + offset:pos + size].split(b'\0')[0]
            if name.endswith(b'/libswiftWebKit.dylib'):
                raise ValueError('Launch requires libswiftWebKit.dylib')
        pos += size
    if pos != 32 + command_bytes:
        raise ValueError('Invalid Mach-O command length')


if __name__ == '__main__':
    for path in sys.argv[1:]:
        check(Path(path).read_bytes())
        print('No hard dependency on the Swift WebKit overlay:', path)
