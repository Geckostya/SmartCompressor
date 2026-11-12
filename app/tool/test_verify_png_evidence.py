import pathlib
import struct
import tempfile
import unittest
import zlib

from verify_png_evidence import validate_png, verify_directory


def png():
    def chunk(kind, data):
        return (struct.pack('>I', len(data)) + kind + data +
                struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff))
    return (b'\x89PNG\r\n\x1a\n' +
            chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 1, 8, 2, 0, 0, 0)) +
            chunk(b'IDAT', zlib.compress(b'\0\0\0\0')) + chunk(b'IEND', b''))


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = pathlib.Path(self.directory.name) / 'capture.png'

    def test_valid_png_and_exact_capture_count(self):
        self.path.write_bytes(png())
        self.assertEqual(verify_directory(self.directory.name, 1), 1)
        with self.assertRaises(ValueError):
            verify_directory(self.directory.name, 2)

    def test_run_as_error_is_not_a_capture(self):
        self.path.write_bytes(b'run-as: unknown package: com.example.smart_compressor\n')
        with self.assertRaises(ValueError):
            validate_png(self.path)

    def test_truncated_capture_is_rejected(self):
        self.path.write_bytes(png()[:-3])
        with self.assertRaises(ValueError):
            validate_png(self.path)

    def test_corrupt_capture_is_rejected(self):
        data = bytearray(png())
        data[20] ^= 1
        self.path.write_bytes(data)
        with self.assertRaises(ValueError):
            validate_png(self.path)


if __name__ == '__main__':
    unittest.main()
