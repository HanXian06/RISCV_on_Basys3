"""Decode a caller-selected result range and save the original readback."""

import json
import tempfile
from collections.abc import Mapping
from contextlib import suppress
from datetime import datetime, timezone
from pathlib import Path
from struct import iter_unpack


_WORD_FORMATS = {"u32": "<I", "i32": "<i", "hex": "<I"}
RESULT_KINDS = ("u32", "i32", "hex", "utf8", "raw")


def decode_result(payload: bytes, kind: str = "u32", offset: int = 0, count: int | None = None) -> dict:
    """Offset is in bytes. Count is in words for numeric types and bytes otherwise."""
    if not isinstance(payload, bytes):
        raise ValueError("result payload must be bytes")
    if kind not in RESULT_KINDS:
        raise ValueError(f"unsupported result type {kind!r}")
    if isinstance(offset, bool) or not isinstance(offset, int) or not 0 <= offset <= len(payload):
        raise ValueError("result offset is outside the payload")

    available = len(payload) - offset
    unit_size = 4 if kind in _WORD_FORMATS else 1
    if count is None:
        count, trailing_bytes = divmod(available, unit_size)
        if trailing_bytes:
            raise ValueError("numeric result range must contain whole 32-bit words")
    if isinstance(count, bool) or not isinstance(count, int) or not 0 <= count <= available // unit_size:
        raise ValueError("result count is outside the payload")

    byte_count = count * unit_size
    selection = payload[offset:offset + byte_count]
    if kind == "utf8":
        values = selection.decode("utf-8")
    elif kind == "raw":
        values = list(selection)
    else:
        values = [word for (word,) in iter_unpack(_WORD_FORMATS[kind], selection)]
        if kind == "hex":
            values = [f"0x{word:08X}" for word in values]
    return {
        "kind": kind,
        "offset": offset,
        "count": count,
        "byte_count": byte_count,
        "payload_bytes": len(payload),
        "values": values,
    }


def save_results(
    payload: bytes,
    directory: str | Path,
    kind: str = "u32",
    offset: int = 0,
    count: int | None = None,
    metadata: Mapping | None = None,
) -> dict:
    """Write result.bin and result.json under a unique run directory."""
    decoded = decode_result(payload, kind, offset, count)
    if metadata is not None and not isinstance(metadata, Mapping):
        raise ValueError("result metadata must be a mapping")
    now = datetime.now(timezone.utc)
    contents = {
        **decoded,
        "saved_utc": now.isoformat(),
        "metadata": dict(metadata) if metadata is not None else {},
    }
    try:
        json_text = json.dumps(contents, ensure_ascii=False, indent=2, allow_nan=False)
        json_bytes = (json_text + "\n").encode("utf-8")
    except (TypeError, ValueError) as exc:
        raise ValueError(f"result metadata cannot be represented as JSON: {exc}") from exc

    root = Path(directory).expanduser()
    try:
        root.mkdir(parents=True, exist_ok=True)
        run_dir = Path(tempfile.mkdtemp(prefix=now.strftime("run-%Y%m%dT%H%M%SZ-"), dir=root))
        binary_path = run_dir / "result.bin"
        json_path = run_dir / "result.json"
        try:
            binary_path.write_bytes(payload)
            json_path.write_bytes(json_bytes)
        except OSError:
            with suppress(OSError):
                binary_path.unlink(missing_ok=True)
                json_path.unlink(missing_ok=True)
                run_dir.rmdir()
            raise
    except OSError as exc:
        raise RuntimeError(f"failed to save results in {root}: {exc}") from exc

    return {
        "directory": run_dir,
        "binary_path": binary_path,
        "json_path": json_path,
        "decoded": decoded,
    }
