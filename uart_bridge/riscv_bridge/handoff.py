"""Input injection and explicit publication to a native host caller."""
import json
import tempfile
from pathlib import Path

from .config import atomic_write


def _number(value):
    if isinstance(value, str):
        return int(value, 0)
    if type(value) is not int:
        raise ValueError('地址和数值必须是整数')
    return value


def apply_inputs(dmem_words, config):
    if not isinstance(config, dict) or not isinstance(config.get('writes', []), list):
        raise ValueError('输入JSON应为包含writes数组的对象')
    result = dict(dmem_words)
    for write in config.get('writes', []):
        address = _number(write['address'])
        values = write['values']
        kind = write.get('type', 'u32')
        if kind not in ('u32', 'i32') or not isinstance(values, list):
            raise ValueError('输入支持u32/i32数值数组')
        if address % 4 or address < 0x1000 or address + len(values)*4 > 0x6800:
            raise ValueError('输入须按4Byte对齐，位于DMEM静态区0x1000..0x67FF')
        for i, raw in enumerate(values):
            value = _number(raw)
            low, high = (-0x80000000, 0x7FFFFFFF) if kind == 'i32' else (0, 0xFFFFFFFF)
            if not low <= value <= high:
                raise ValueError(f'输入超出{kind}范围：{value}')
            result[address//4 + i] = value & 0xFFFFFFFF
    return result


def publish_handoff(payload, saved, output_root):
    decoded = saved['decoded']
    start, length = decoded['offset'], decoded['byte_count']
    if start < 0 or length < 0 or start + length > len(payload):
        raise ValueError('交还范围超出接收数据')
    root = Path(output_root).resolve()
    root.mkdir(parents=True, exist_ok=True)
    effective = Path(saved['directory']).resolve() / 'effective.bin'
    record = {
        'ok': True,
        'directory': str(Path(saved['directory']).resolve()),
        'binary_path': str(Path(saved['binary_path']).resolve()),
        'json_path': str(Path(saved['json_path']).resolve()),
        'effective_binary_path': str(effective),
        **decoded,
    }
    # Publish the JSON last; it is the completion marker for the calling program.
    atomic_write(effective, payload[start:start+length])
    atomic_write(root/'latest_result.json', (json.dumps(record, ensure_ascii=False, indent=2, allow_nan=False)+'\n').encode('utf-8'))
    return record


def ensure_output_directory(directory):
    root = Path(directory).expanduser().resolve()
    root.mkdir(parents=True,exist_ok=True)
    with tempfile.TemporaryFile(prefix='.bridge-write-check-',dir=root) as probe:
        probe.write(b'check')
        probe.flush()
    return root
