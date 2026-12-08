"""Run one FPGA upload and readback over a pySerial-compatible port."""

import math
import time
from collections.abc import Mapping
from contextlib import closing

from .protocol import (
    DMEM_WORDS,
    FINISH_INSTRUCTION,
    FINISH_WORD_ADDRESS,
    FRAME_SIZE,
    IMEM_WORDS,
    Command,
    decode_frame,
    encode_frame,
)


class SessionError(RuntimeError):
    """The UART transaction failed."""


class SessionCancelled(SessionError):
    """The caller requested cancellation."""


def _integer(value) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _seconds(value, label: str, allow_zero: bool = False) -> float:
    try:
        if isinstance(value, bool) or not isinstance(value, (float, int)):
            raise ValueError
        seconds = float(value)
    except (OverflowError, ValueError):
        seconds = math.nan
    if not math.isfinite(seconds) or seconds < 0 or (seconds == 0 and not allow_zero):
        range_description = "nonnegative" if allow_zero else "positive"
        raise ValueError(f"{label} must be a finite {range_description} number")
    return seconds


def _upload_frames(words: Mapping[int, int], capacity: int, command: Command) -> list[bytes]:
    if not isinstance(words, Mapping):
        raise ValueError(f"{command.name} image must map word addresses to values")
    frames = {}
    for address, value in words.items():
        if not _integer(address) or not 0 <= address < capacity:
            raise ValueError(f"{command.name} word address {address!r} is outside 0..{capacity - 1}")
        if command == Command.WRITE_IMEM and address == FINISH_WORD_ADDRESS:
            if value != FINISH_INSTRUCTION:
                raise ValueError(f"IMEM word 0x{address:04X} must contain 0x{FINISH_INSTRUCTION:08X}")
        frames[address] = encode_frame(command, address, value)
    return [frames[address] for address in sorted(frames)]


def _check_cancelled(cancel_event) -> None:
    if cancel_event is not None and cancel_event.is_set():
        raise SessionCancelled("UART transaction cancelled")


def _pause(seconds: float, cancel_event) -> None:
    if seconds:
        if cancel_event is None:
            time.sleep(seconds)
        else:
            cancel_event.wait(seconds)
    _check_cancelled(cancel_event)


def _write_frame(uart, frame: bytes, write_timeout: float, cancel_event) -> None:
    deadline = time.monotonic() + write_timeout
    sent = 0
    while sent < len(frame):
        _check_cancelled(cancel_event)
        remaining_time = deadline - time.monotonic()
        if remaining_time <= 0:
            raise SessionError(f"serial write timed out after {sent} of {len(frame)} bytes")
        written = uart.write(frame[sent:])
        if not _integer(written) or not 0 <= written <= len(frame) - sent:
            raise SessionError(f"serial write returned an invalid byte count {written!r}")
        sent += written
        if time.monotonic() >= deadline:
            raise SessionError(f"serial write timed out after {sent} of {len(frame)} bytes")
        if written == 0:
            _pause(min(0.001, remaining_time), cancel_event)

    # Wait in short intervals before flush so a stalled driver output queue respects the deadline.
    while getattr(uart, "out_waiting", 0):
        remaining_time = deadline - time.monotonic()
        if remaining_time <= 0:
            raise SessionError("serial write timed out waiting for the output buffer to drain")
        _pause(min(0.001, remaining_time), cancel_event)
    _check_cancelled(cancel_event)
    uart.flush()


def _read_result(uart, first_address: int, count: int, timeout: float, cancel_event) -> bytes:
    deadline = time.monotonic() + timeout
    payload = bytearray()
    for index in range(count):
        expected_address = first_address + index
        wire = bytearray()
        while len(wire) < FRAME_SIZE:
            _check_cancelled(cancel_event)
            remaining_time = deadline - time.monotonic()
            if remaining_time <= 0:
                break
            chunk = uart.read(FRAME_SIZE - len(wire))
            _check_cancelled(cancel_event)
            if time.monotonic() >= deadline:
                break
            if chunk:
                wire.extend(chunk)
            elif not uart.is_open:
                raise SessionError("serial port closed during readback")
            else:
                _pause(min(0.001, remaining_time), cancel_event)
        if len(wire) < FRAME_SIZE:
            raise SessionError(
                f"serial read timed out after {index} of {count} reply frames "
                f"({len(wire)} of {FRAME_SIZE} bytes in the next frame)"
            )
        try:
            reply = decode_frame(bytes(wire))
        except ValueError as exc:
            raise SessionError(f"invalid reply for word 0x{expected_address:04X}: {exc}") from exc
        if reply.command != Command.READ_DMEM:
            raise SessionError(f"invalid reply command 0x{reply.command:02X}, expected 0x05")
        if reply.address != expected_address:
            raise SessionError(
                f"reply word address 0x{reply.address:04X}, expected 0x{expected_address:04X}"
            )
        payload.extend(reply.value.to_bytes(4, "little"))
    return bytes(payload)


def run_session(
    imem_words,
    dmem_words,
    read_addr,
    read_count,
    port,
    baud=1000000,
    timeout=30.0,
    frame_gap=0.0002,
    log=None,
    cancel_event=None,
    serial_factory=None,
) -> bytes:
    """Upload word-addressed images, run once, and return verified little-endian bytes.

    `timeout` covers all reply frames after the single READ has been sent. The
    serial factory takes pySerial constructor options and returns a closed port.
    """
    if not isinstance(port, str) or not port.strip():
        raise ValueError("a serial port name is required")
    port = port.strip()
    if not _integer(baud) or baud <= 0:
        raise ValueError("baud rate must be a positive integer")
    timeout = _seconds(timeout, "reply timeout")
    frame_gap = _seconds(frame_gap, "frame gap", allow_zero=True)
    if not _integer(read_addr) or not 0 <= read_addr < DMEM_WORDS:
        raise ValueError(f"read start word address must be in 0..{DMEM_WORDS - 1}")
    if not _integer(read_count) or not 1 <= read_count <= DMEM_WORDS - read_addr:
        raise ValueError(f"read word count must be in 1..{DMEM_WORDS - read_addr} at that address")
    imem_frames = _upload_frames(imem_words, IMEM_WORDS, Command.WRITE_IMEM)
    dmem_frames = _upload_frames(dmem_words, DMEM_WORDS, Command.WRITE_DMEM)
    _check_cancelled(cancel_event)

    if serial_factory is None:
        try:
            import serial
        except ImportError as exc:
            raise SessionError("pySerial is required to open the FPGA serial port") from exc
        serial_factory = serial.Serial

    # An 8N1 byte takes ten wire bits. Allow time for both driver and line transmission.
    write_timeout = max(0.25, 4 * FRAME_SIZE * 10 / baud)

    def report(message):
        if log is not None:
            log(message)

    try:
        with closing(serial_factory(
            port=None, baudrate=baud, bytesize=8, parity="N", stopbits=1,
            timeout=min(timeout, 0.05), write_timeout=write_timeout,
            xonxoff=False, rtscts=False, dsrdtr=False,
        )) as uart:
            uart.dtr = False
            uart.rts = False
            uart.port = port
            _check_cancelled(cancel_event)
            uart.open()
            _check_cancelled(cancel_event)
            uart.reset_input_buffer()
            uart.reset_output_buffer()
            report(f"串口已打开，{port} · {baud} baud · 8N1")

            def send(frame: bytes) -> None:
                _write_frame(uart, frame, write_timeout, cancel_event)
                _pause(frame_gap, cancel_event)

            send(encode_frame(Command.RESET_CPU))
            report("已发送 RESET_CPU")
            for name, frames in (("IMEM", imem_frames), ("DMEM", dmem_frames)):
                for index, frame in enumerate(frames, 1):
                    send(frame)
                    if index % 256 == 0 or index == len(frames):
                        report(f"{name} 已发送 {index}/{len(frames)} 字")
            # Prior readback may reach the host while this job is being uploaded.
            _check_cancelled(cancel_event)
            uart.reset_input_buffer()
            send(encode_frame(Command.RUN))
            report("已发送 RUN")
            _write_frame(uart, encode_frame(Command.READ_DMEM, read_addr, read_count),
                         write_timeout, cancel_event)
            report(f"已发送 READ_DMEM，从字地址 0x{read_addr:04X} 等待读回 {read_count} 字")
            payload = _read_result(uart, read_addr, read_count, timeout, cancel_event)
    except (OSError, EOFError) as exc:
        raise SessionError(f"serial I/O failed on {port}: {exc}") from exc

    report(f"已校验全部 {read_count} 字回包")
    return payload
