import struct
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory


def make_elf(*, entry=0, flags=0, text=0x00000013, finish=0x0000006F,
             data_address=0x1000, bss_size=4, unknown_section=False, result_value=None,
             data_flags=2):
    """Construct a small ELF32 with explicit, separate RISC-V load segments."""
    names = b"\x00.text\x00.finish\x00.rodata\x00.bss\x00.shstrtab\x00.mystery\x00.result\x00"
    section_headers = [
        # name, type, flags, address, file offset, size, link, info, alignment, entsize
        (0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
        (names.index(b".text"), 1, 6, 0, 0x100, 4, 0, 0, 4, 0),
        (names.index(b".finish"), 1, 6, 0xFFC, 0x104, 4, 0, 0, 4, 0),
        (names.index(b".rodata"), 1, data_flags, data_address, 0x108, 3, 0, 0, 1, 0),
        (names.index(b".bss"), 8, 3, data_address + 4, 0x10B, bss_size, 0, 0, 4, 0),
        (names.index(b".shstrtab"), 3, 0, 0, 0x120, len(names), 0, 0, 1, 0),
    ]
    if unknown_section:
        section_headers.append((names.index(b".mystery"), 1, 2, data_address + 3,
                                0x10B, 1, 0, 0, 1, 0))
    segments = [(1, 0x100, 0, 0, 4, 4, 5, 4),
                (1, 0x104, 0xFFC, 0xFFC, 4, 4, 5, 4),
                (1, 0x108, data_address, data_address, 3, 4 + bss_size, 6, 4)]
    if result_value is not None:
        section_headers.append((names.index(b".result"), 1, 3, 0x7800,
                                0x110, 4, 0, 0, 4, 0))
        segments.append((1, 0x110, 0x7800, 0x7800, 4, 4, 6, 4))
    ident = b"\x7fELF\x01\x01\x01".ljust(16, b"\x00")
    header = struct.pack("<16sHHIIIIIHHHHHH", ident, 2, 243, 1, entry, 52, 0x180,
                         flags, 52, 32, len(segments), 40, len(section_headers), 5)
    content = (header + b"".join(struct.pack("<8I", *segment) for segment in segments))
    content = content.ljust(0x100, b"\x00") + struct.pack("<II", text, finish) + b"\x12\x34\x56"
    if result_value is not None:
        content = content.ljust(0x110, b"\x00") + struct.pack("<I", result_value)
    content = content.ljust(0x120, b"\x00") + names
    return content.ljust(0x180, b"\x00") + b"".join(
        struct.pack("<10I", *section) for section in section_headers
    )


class ElfTests(unittest.TestCase):
    def load_fixture(self, **changes):
        from riscv_bridge.elf import load_elf

        with TemporaryDirectory() as temp:
            path = Path(temp) / "program.elf"
            path.write_bytes(make_elf(**changes))
            return load_elf(path)

    def test_segment_contents_are_exported_as_little_endian_words_in_the_right_bank(self):
        image = self.load_fixture()
        self.assertEqual(len(image.imem_words), 1024)
        self.assertEqual(image.imem_words[0], 0x13)
        self.assertEqual(image.imem_words[0x3FE], 0x13)
        self.assertEqual(image.imem_words[0x3FF], 0x6F)
        self.assertNotIn(0x400, image.imem_words)
        self.assertEqual(image.dmem_words[0x400], 0x00563412)
        self.assertEqual(image.dmem_words[0x401], 0)
        self.assertEqual(image.dmem_words[0x1E00], 0)
        self.assertEqual(image.dmem_words[0x1FFF], 0)
        self.assertNotIn(0x2000, image.dmem_words)

    def test_rejects_nonzero_entry_and_incorrect_finish(self):
        with self.assertRaisesRegex(ValueError, "entry"):
            self.load_fixture(entry=4)
        with self.assertRaisesRegex(ValueError, "finish"):
            self.load_fixture(finish=0x13)

    def test_rejects_static_load_crossing_into_reserved_stack(self):
        with self.assertRaisesRegex(ValueError, "stack|DMEM"):
            self.load_fixture(data_address=0x67FC)

    def test_rejects_non_base_rv32i_instructions_even_with_clear_elf_flags(self):
        for name, instruction in [("compressed", 0x00010001),
                                  ("M extension", 0x02000033), ("ecall", 0x73)]:
            with self.subTest(instruction=name):
                with self.assertRaisesRegex(ValueError, "RV32I"):
                    self.load_fixture(text=instruction)

    def test_rejects_compressed_elf_flag(self):
        with self.assertRaisesRegex(ValueError, "RV32I"):
            self.load_fixture(flags=1)

    def test_rejects_unknown_allocated_section(self):
        with self.assertRaisesRegex(ValueError, r"\.mystery"):
            self.load_fixture(unknown_section=True)

    def test_applies_result_section_initializer_over_zero_filled_bank(self):
        image = self.load_fixture(result_value=0xE1234567)
        self.assertEqual(image.dmem_words[0x1E00], 0xE1234567)
        self.assertEqual(image.dmem_words[0x1E01], 0)

    def test_rejects_compression_on_allocated_elf_sections(self):
        with self.assertRaisesRegex(ValueError, "flags for .rodata"):
            self.load_fixture(data_flags=0x802)
