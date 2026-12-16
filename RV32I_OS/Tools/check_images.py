"""核对生成文件，禁止通过本工具改动内存文件。"""
from pathlib import Path
import hashlib
root=Path(__file__).resolve().parents[1]
build=root/"Build"
rom=(build/"os.bin").read_bytes()
words=[int(x,16) for x in (build/"os.hex").read_text().splitlines()]
coe=(build/"os.coe").read_text().strip().split("vector=")[1].strip().strip(";")
assert len(rom)==16384
assert len(words)==32768 and [int(x,16) for x in coe.split(",")]==words
assert b"".join(w.to_bytes(4,"little") for w in words)==rom.ljust(128*1024,b"\0")
print("Images match. SHA-256",hashlib.sha256(rom).hexdigest())
disk=root/"Computer/memory.bin"
if disk.exists():
    assert disk.stat().st_size==64*1024*1024
    print("Disk size OK")
