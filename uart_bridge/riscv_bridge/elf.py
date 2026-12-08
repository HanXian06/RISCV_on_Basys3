"""Load linked RV32I sections into the bridge's word-addressed memory banks."""

from dataclasses import dataclass
from pathlib import Path
from struct import error as StructError, iter_unpack


WORD_SIZE = 4
IMEM_END = 0x1000
FINISH_ADDR = IMEM_END - WORD_SIZE
FINISH_WORD = 0x0000006F  # jal x0, 0
NOP = 0x00000013
STATIC_BEGIN = 0x1000
STACK_BEGIN = 0x6800
RESULT_BEGIN = 0x7800
DMEM_END = 0x8000
RESULT_WORD_ADDR = RESULT_BEGIN // WORD_SIZE
RESULT_WORD_COUNT = (DMEM_END - RESULT_BEGIN) // WORD_SIZE

SHF_WRITE = 1
SHF_ALLOC = 2
SHF_EXECINSTR = 4
SHF_TLS = 0x400
SHF_COMPRESSED = 0x800
PF_X = 1
PF_W = 2

# Address limits below are CPU byte addresses, with exclusive upper bounds.
SECTION_RANGES = {
    ".text": (0, FINISH_ADDR),
    ".finish": (FINISH_ADDR, IMEM_END),
    ".rodata": (STATIC_BEGIN, STACK_BEGIN),
    ".data": (STATIC_BEGIN, STACK_BEGIN),
    ".bss": (STATIC_BEGIN, STACK_BEGIN),
    ".result": (RESULT_BEGIN, DMEM_END),
}


@dataclass(frozen=True)
class ElfImage:
    imem_words: dict[int, int]
    dmem_words: dict[int, int]
    sections: dict[str, dict[str, int]]


def _is_rv32i(instruction: int) -> bool:
    opcode = instruction & 0x7F
    funct3 = (instruction >> 12) & 7
    funct7 = instruction >> 25
    if opcode in (0x17, 0x37, 0x6F):  # AUIPC, LUI, JAL
        return True
    if opcode == 0x67:  # JALR
        return funct3 == 0
    if opcode == 0x63:  # branches
        return funct3 in (0, 1, 4, 5, 6, 7)
    if opcode == 0x03:  # loads
        return funct3 in (0, 1, 2, 4, 5)
    if opcode == 0x23:  # stores
        return funct3 in (0, 1, 2)
    if opcode == 0x13:  # immediate ALU, including RV32 shift encodings
        if funct3 == 1:
            return funct7 == 0
        if funct3 == 5:
            return funct7 in (0, 0x20)
        return True
    if opcode == 0x33:  # register ALU, excluding the M-extension encodings
        return funct7 == 0 or (funct7 == 0x20 and funct3 in (0, 5))
    if opcode == 0x0F:  # base FENCE encoding, excluding FENCE.I and FENCE.TSO
        return (instruction & 0xF00FFFFF) == 0x0F
    return False


def _validate_load_segments(elf, file_size):
    loads = []
    for segment in elf.iter_segments():
        kind = segment["p_type"]
        if kind in ("PT_DYNAMIC", "PT_INTERP", "PT_TLS", "PT_SHLIB"):
            raise ValueError(f"Unsupported ELF program header {kind}")
        if kind != "PT_LOAD":
            continue
        start = segment["p_vaddr"]
        memory_size = segment["p_memsz"]
        file_bytes = segment["p_filesz"]
        if file_bytes > memory_size:
            raise ValueError("ELF load segment file size exceeds its memory size")
        if not memory_size:
            continue
        end = start + memory_size
        executable = bool(segment["p_flags"] & PF_X)
        if start != segment["p_paddr"] or segment["p_offset"] + file_bytes > file_size:
            raise ValueError("ELF load segment must have identical load and CPU addresses and valid file bounds")
        if executable:
            if end > IMEM_END or segment["p_flags"] & PF_W:
                raise ValueError(f"Executable ELF load segment lies outside read-only IMEM at 0x{start:X}–0x{end - 1:X}")
        elif not (STATIC_BEGIN <= start < end <= STACK_BEGIN or RESULT_BEGIN <= start < end <= DMEM_END):
            raise ValueError(f"ELF load segment at 0x{start:X}–0x{end - 1:X} lies outside the static or result DMEM bank")
        if any(start < prior["p_vaddr"] + prior["p_memsz"] and prior["p_vaddr"] < end for prior in loads):
            raise ValueError(f"Overlapping ELF load segments at 0x{start:X}")
        loads.append(segment)
    return loads


def _check_section(section, loads):
    name = section.name
    if name not in SECTION_RANGES:
        raise ValueError(f"Unsupported allocated ELF section {name!r}")
    start = section["sh_addr"]
    size = section["sh_size"]
    end = start + size
    lower, upper = SECTION_RANGES[name]
    if not lower <= start < end <= upper:
        raise ValueError(f"ELF section {name} at 0x{start:X}–0x{end - 1:X} is outside its bank")

    flags = section["sh_flags"]
    kind = section["sh_type"]
    executable = name in (".text", ".finish")
    if flags & (SHF_TLS | SHF_COMPRESSED) or bool(flags & SHF_EXECINSTR) != executable:
        raise ValueError(f"Unsupported ELF section flags for {name}")
    if name in (".text", ".finish", ".rodata") and flags & SHF_WRITE:
        raise ValueError(f"ELF section {name} must be read-only")
    expected_types = {
        ".bss": ("SHT_NOBITS",),
        ".result": ("SHT_PROGBITS", "SHT_NOBITS"),
    }.get(name, ("SHT_PROGBITS",))
    if kind not in expected_types:
        raise ValueError(f"Unexpected ELF section type {kind} for {name}")

    for segment in loads:
        delta = start - segment["p_vaddr"]
        if executable != bool(segment["p_flags"] & PF_X) or not 0 <= delta <= segment["p_memsz"] - size:
            continue
        if kind != "SHT_NOBITS" and (
            delta + size > segment["p_filesz"] or section["sh_offset"] != segment["p_offset"] + delta
        ):
            continue
        return
    raise ValueError(f"ELF section {name} is not backed by a matching load segment")


def _read_image(elf, file_size):
    if (elf.elfclass != 32 or not elf.little_endian
            or elf["e_machine"] != "EM_RISCV" or elf["e_type"] != "ET_EXEC"):
        raise ValueError("Expected a little-endian ELF32 RISC-V executable")
    if elf["e_entry"] != 0:
        raise ValueError(f"ELF entry must be 0x0 (found 0x{elf['e_entry']:X})")
    if elf["e_flags"] != 0:
        raise ValueError(f"ELF flags 0x{elf['e_flags']:X} are incompatible with RV32I/ILP32")

    loads = _validate_load_segments(elf, file_size)
    imem_words = dict.fromkeys(range(IMEM_END // WORD_SIZE), NOP)
    dmem = bytearray(DMEM_END)
    dmem_indices = set(range(RESULT_WORD_ADDR, DMEM_END // WORD_SIZE))
    sections = {}
    for section in elf.iter_sections():
        size = section["sh_size"]
        if not size or not section["sh_flags"] & SHF_ALLOC:
            continue
        _check_section(section, loads)
        name = section.name
        start = section["sh_addr"]
        end = start + size
        if name in sections or any(
            start < entry["address"] + entry["size"] and entry["address"] < end
            for entry in sections.values()
        ):
            raise ValueError(f"Duplicate or overlapping ELF section {name}")
        sections[name] = {"address": start, "size": size}
        if name in (".text", ".finish"):
            if start % WORD_SIZE or size % WORD_SIZE:
                raise ValueError(f"Executable ELF section {name} is not aligned to RV32I words")
            for index, (instruction,) in enumerate(iter_unpack("<I", section.data()), start // WORD_SIZE):
                if not _is_rv32i(instruction):
                    raise ValueError(f"Unsupported RV32I instruction 0x{instruction:08X} at byte address 0x{index * WORD_SIZE:03X}")
                imem_words[index] = instruction
        else:
            if section["sh_type"] != "SHT_NOBITS":
                dmem[start:end] = section.data()
            dmem_indices.update(range(start // WORD_SIZE, (end + WORD_SIZE - 1) // WORD_SIZE))

    if sections.get(".text", {}).get("address") != 0:
        raise ValueError("ELF .text must start at the entry address 0x0")
    if sections.get(".finish", {}).get("size") != WORD_SIZE or imem_words[FINISH_ADDR // WORD_SIZE] != FINISH_WORD:
        raise ValueError("ELF .finish must contain only jal x0, 0 (0x0000006F) at 0x0FFC")

    dmem_words = {
        index: int.from_bytes(dmem[index * WORD_SIZE:(index + 1) * WORD_SIZE], "little")
        for index in sorted(dmem_indices)
    }
    return ElfImage(imem_words, dmem_words, sections)


def load_elf(path: Path) -> ElfImage:
    """Validate a firmware ELF and export loadable sections as UART word addresses."""
    try:
        from elftools.common.exceptions import ELFError
        from elftools.elf.elffile import ELFFile
    except ImportError as error:
        raise RuntimeError("pyelftools is required to load firmware ELF files") from error

    path = Path(path)
    try:
        with path.open("rb") as stream:
            file_size = stream.seek(0, 2)
            stream.seek(0)
            return _read_image(ELFFile(stream), file_size)
    except (OSError, ELFError, StructError, UnicodeError) as error:
        raise ValueError(f"Could not load ELF {path}: {error}") from error
