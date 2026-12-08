import unittest

from riscv_bridge import protocol


class ProtocolTests(unittest.TestCase):
    def test_wire_encoding_uses_little_endian_and_excludes_header_from_sum(self):
        wire = protocol.encode_frame(protocol.Command.WRITE_IMEM, 0x123, 0x12345678)
        self.assertEqual(wire, bytes.fromhex("AA 01 23 01 78 56 34 12 39"))

    def test_read_reply_preserves_unsigned_word_and_zero_bytes(self):
        frame = protocol.decode_frame(bytes.fromhex("AA 05 00 1E FF FF FF FF 1F"))
        self.assertEqual((frame.command, frame.address, frame.value), (5, 0x1E00, 0xFFFFFFFF))

    def test_rejects_invalid_frames(self):
        frames = [
            "AA 05",
            "AB 05 00 1E 00 00 00 00 23",
            "AA 05 00 1E 00 00 00 00 24",
            "AA 06 00 1E 00 00 00 00 24",
        ]
        for frame in frames:
            with self.subTest(frame=frame), self.assertRaises(ValueError):
                protocol.decode_frame(bytes.fromhex(frame))

    def test_rejects_fields_outside_wire_width(self):
        for address, value in [(-1, 0), (65536, 0), (0, -1), (0, 2**32)]:
            with self.subTest(address=address, value=value), self.assertRaises(ValueError):
                protocol.encode_frame(protocol.Command.WRITE_DMEM, address, value)
