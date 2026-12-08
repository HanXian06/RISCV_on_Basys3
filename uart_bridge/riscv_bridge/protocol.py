"""Nine-byte serial frames shared by the bridge and FPGA."""

from dataclasses import dataclass
from enum import IntEnum
from struct import Struct


FRAME_HEADER = 0xAA
FRAME_SIZE = 9
IMEM_WORDS = 1024
DMEM_WORDS = 8192
FINISH_WORD_ADDRESS = IMEM_WORDS - 1
FINISH_INSTRUCTION = 0x0000006F
_BODY = Struct("<BHI")


class Command(IntEnum):
    WRITE_IMEM = 1
    WRITE_DMEM = 2
    RESET_CPU = 3
    RUN = 4
    READ_DMEM = 5


@dataclass(frozen=True)
class Frame:
    command: Command
    address: int
    value: int


def _command(value: int) -> Command:
    if not isinstance(value, int) or isinstance(value, bool):
        raise ValueError(f"invalid frame command {value!r}")
    try:
        return Command(value)
    except ValueError as exc:
        raise ValueError(f"unknown frame command 0x{value:02X}") from exc


def _check_unsigned(value: int, bits: int, field: str) -> None:
    if isinstance(value, bool) or not isinstance(value, int) or not 0 <= value < 1 << bits:
        raise ValueError(f"frame {field} must be an unsigned {bits}-bit integer")


def encode_frame(command: int, address: int = 0, value: int = 0) -> bytes:
    """Encode an unescaped frame. Its checksum covers the seven body bytes."""
    command = _command(command)
    _check_unsigned(address, 16, "address")
    _check_unsigned(value, 32, "value")
    body = _BODY.pack(command, address, value)
    return bytes([FRAME_HEADER]) + body + bytes([sum(body) & 0xFF])


def decode_frame(wire: bytes) -> Frame:
    if len(wire) != FRAME_SIZE:
        raise ValueError(f"frame length is {len(wire)} bytes, expected {FRAME_SIZE}")
    if wire[0] != FRAME_HEADER:
        raise ValueError(f"invalid frame header 0x{wire[0]:02X}, expected 0xAA")
    body = wire[1:-1]
    expected_checksum = sum(body) & 0xFF
    if wire[-1] != expected_checksum:
        raise ValueError(f"frame checksum is 0x{wire[-1]:02X}, expected 0x{expected_checksum:02X}")
    command, address, value = _BODY.unpack(body)
    return Frame(_command(command), address, value)
