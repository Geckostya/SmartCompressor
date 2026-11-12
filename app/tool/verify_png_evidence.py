"""Validate emulator captures, rejecting adb/run-as text disguised as PNG."""
from pathlib import Path
import struct
import sys
import zlib


def validate_png(path):
    path = Path(path)
    if path.stat().st_size > 16 * 1024 * 1024:
        raise ValueError('capture exceeds evidence limit')
    data = path.read_bytes()
    if not data.startswith(b'\x89PNG\r\n\x1a\n'):
        raise ValueError('capture is not a PNG')
    position = 8
    header = False
    pixels = False
    while position + 12 <= len(data):
        size = struct.unpack_from('>I', data, position)[0]
        end = position + 12 + size
        if end > len(data):
            raise ValueError('truncated PNG chunk')
        kind = data[position + 4:position + 8]
        payload = data[position + 8:position + 8 + size]
        crc = struct.unpack_from('>I', data, position + 8 + size)[0]
        if zlib.crc32(kind + payload) & 0xffffffff != crc:
            raise ValueError('PNG checksum mismatch')
        if not header:
            if kind != b'IHDR' or size != 13:
                raise ValueError('missing PNG header')
            width, height = struct.unpack_from('>II', payload)
            if not (0 < width <= 4096 and 0 < height <= 4096):
                raise ValueError('invalid evidence dimensions')
            header = True
        if kind == b'IDAT':
            pixels = True
        if kind == b'IEND':
            if size or end != len(data) or not pixels:
                raise ValueError('invalid PNG end')
            return
        position = end
    raise ValueError('incomplete PNG')


def verify_directory(directory, expected):
    paths = list(Path(directory).glob('*.png'))
    if len(paths) != expected:
        raise ValueError(f'expected {expected} captures, found {len(paths)}')
    for path in paths:
        validate_png(path)
    return len(paths)


if __name__ == '__main__':
    try:
        print(f'Validated {verify_directory(sys.argv[1], int(sys.argv[2]))} PNG captures')
    except (ValueError, OSError, IndexError) as error:
        print(f'Evidence validation failed: {error}', file=sys.stderr)
        sys.exit(1)
