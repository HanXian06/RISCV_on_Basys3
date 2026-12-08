import json
import tempfile
import unittest
from pathlib import Path

from riscv_bridge.result import decode_result, save_results


class ResultTests(unittest.TestCase):
    def test_signed_and_unsigned_word_decoding(self):
        payload = bytes.fromhex("FF FF FF FF 00 00 00 80")
        self.assertEqual(decode_result(payload, "i32")["values"], [-1, -2147483648])
        self.assertEqual(decode_result(payload)["values"], [4294967295, 2147483648])

    def test_hex_uses_byte_offset_and_explicit_word_count(self):
        payload = bytes.fromhex("BA FE 78 56 34 12 00")
        decoded = decode_result(payload, "hex", 2, 1)
        self.assertEqual(decoded, {
            "kind": "hex", "offset": 2, "count": 1, "byte_count": 4,
            "payload_bytes": 7, "values": ["0x12345678"],
        })

    def test_text_and_raw_decode_without_discarding_nul_bytes(self):
        payload = b"prefix" + "复\0旦".encode("utf-8")
        self.assertEqual(decode_result(payload, "utf8", 6)["values"], "复\0旦")
        self.assertEqual(decode_result(payload, "raw", 6, 4)["values"],
                         [0xE5, 0xA4, 0x8D, 0])

    def test_rejects_unsupported_types_invalid_utf8_and_bad_ranges(self):
        for args in [("u16", 0, 1), ("u32", 0, 2), ("i32", 0, None),
                     ("raw", -1, 1), ("raw", 6, 0), ("raw", 0, -1), ("raw", 0, True),
                     ("utf8", 0, None)]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                decode_result(b"\xFF\x00\x00", *args)

    def test_saves_full_binary_and_json_for_selected_values_without_overwriting(self):
        payload = bytes.fromhex("FF FF FF FF 78 56 34 12")
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            metadata = {"source": "计算.cpp", "read_word_address": 0x1E00, "read_words": 2}
            first = save_results(payload, directory, "u32", 4, 1, metadata)
            second = save_results(payload, directory, "i32", 0, 1, metadata)
            self.assertNotEqual(first["directory"], second["directory"])
            for saved, values in [(first, [0x12345678]), (second, [-1])]:
                self.assertEqual(saved["directory"].parent, directory)
                self.assertEqual(saved["binary_path"].name, "result.bin")
                self.assertEqual(saved["json_path"].name, "result.json")
                self.assertEqual(saved["binary_path"].read_bytes(), payload)
                json_result = json.loads(saved["json_path"].read_text(encoding="utf-8"))
                self.assertEqual((json_result["values"], json_result["metadata"]), (values, metadata))
                self.assertEqual(saved["decoded"]["values"], values)

    def test_invalid_decode_does_not_create_a_run_directory(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            with self.assertRaises(ValueError):
                save_results(b"\x01", directory, "u32")
            self.assertEqual(list(directory.iterdir()), [])

    def test_invalid_json_metadata_does_not_leave_partial_results(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp)
            with self.assertRaises(ValueError):
                save_results(b"\x01", directory, "raw", metadata={"source": "\uD800"})
            self.assertEqual(list(directory.iterdir()), [])
