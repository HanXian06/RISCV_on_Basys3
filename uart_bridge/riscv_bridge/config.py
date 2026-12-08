"""User preferences; no machine-global configuration is changed."""
import json
import os
import tempfile
import time
from dataclasses import asdict, dataclass, fields
from pathlib import Path

from . import BASE

DEFAULT_SETTINGS_PATH = BASE / 'settings.json'


def atomic_write(path, data):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(prefix=path.name+'.',suffix='.tmp',dir=path.parent,delete=False) as stream:
            temporary = Path(stream.name)
            stream.write(data)
        for attempt in range(6):
            try:
                os.replace(temporary, path)
                break
            except PermissionError:
                if attempt == 5:
                    raise
                time.sleep(0.01*(attempt+1))
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


@dataclass
class Settings:
    port: str = ''
    baud: int = 1_000_000
    timeout: float = 30.0
    frame_gap: float = 0.0002
    compiler: str = ''
    save_dir: str = ''
    auto_return: bool = False
    result_kind: str = 'u32'
    result_offset: int = 0
    result_count: int | None = None
    read_addr: int = 0x1E00
    read_count: int = 512
    input_file: str = ''
    last_source: str = ''

    def validate(self):
        import math
        for name in ('baud', 'read_addr', 'read_count', 'result_offset'):
            if type(getattr(self, name)) is not int:
                raise ValueError(f'{name} 必须是整数')
        if self.baud <= 0:
            raise ValueError('波特率必须大于0')
        if not (0 <= self.read_addr < 8192 and 1 <= self.read_count <= 8192 - self.read_addr):
            raise ValueError('读取范围超过 DMEM（地址单位为word）')
        if self.result_offset < 0 or self.result_offset > self.read_count * 4:
            raise ValueError('结果偏移超过接收范围（偏移单位为Byte）')
        if self.result_count is not None and (type(self.result_count) is not int or self.result_count < 0):
            raise ValueError('有效数量必须为非负整数或留空')
        if not (math.isfinite(self.timeout) and self.timeout > 0):
            raise ValueError('接收总超时必须大于0')
        if not (math.isfinite(self.frame_gap) and self.frame_gap >= 0):
            raise ValueError('帧间隔必须为非负数')
        if type(self.auto_return) is not bool:
            raise ValueError('自动交还必须是布尔值')
        if self.result_kind not in ('u32', 'i32', 'hex', 'utf8', 'raw'):
            raise ValueError('不支持的结果类型')
        for name in ('port','compiler','save_dir','input_file','last_source'):
            if not isinstance(getattr(self, name), str):
                raise ValueError(f'{name} 必须为字符串')
        return self


def load_settings(path=DEFAULT_SETTINGS_PATH):
    path = Path(path)
    if not path.exists():
        return Settings()
    try:
        data = json.loads(path.read_text(encoding='utf-8-sig'))
        if not isinstance(data, dict):
            raise ValueError('配置根节点必须是对象')
        known = {f.name for f in fields(Settings)}
        return Settings(**{k:v for k,v in data.items() if k in known}).validate()
    except (TypeError, ValueError) as exc:
        raise ValueError(f'配置文件无效：{path}\n{exc}') from exc


def save_settings(settings, path=DEFAULT_SETTINGS_PATH):
    settings.validate()
    atomic_write(path, (json.dumps(asdict(settings), ensure_ascii=False, indent=2) + '\n').encode('utf-8'))
