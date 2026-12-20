"""Run the linked firmware in a small instruction-level RV32I test machine."""
import ctypes as ct
from pathlib import Path
import os,subprocess,sys
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/"Computer"))
from link import encode,Parser,Host

def build_model():
    dll=ROOT/"Build"/("rv32.dll" if os.name=="nt" else "rv32.so")
    src=ROOT/"Test/rv32.c"
    if not dll.exists() or dll.stat().st_mtime<src.stat().st_mtime:
        subprocess.run(["gcc","-std=c11","-O2","-shared","-fPIC","-Wall","-Wextra",str(src),"-o",str(dll)],check=True)
    return dll

class Machine:
    def __init__(self,host):
        self.host=host
        self.lib=ct.CDLL(str(build_model()))
        self.stat=self.lib.stat_chip
        self.stat.restype=ct.c_uint32
        self.lib.execute.argtypes=[ct.c_uint32]
        self.lib.inject.argtypes=[ct.c_uint32,ct.c_uint32]
        self.lib.reset_chip((ROOT/"Build/os.bin").read_bytes())
        self.fail_up=self.fail_down=False
        self.rx=Parser()
        self.tx=Parser()
    def summary(self):
        return " ".join(f"{label}={self.stat(i):#x}" for i,label in
            [(32,"pc"),(34,"err"),(35,"steps"),(39,"mcause"),(40,"mepc"),(41,"mtval"),(42,"events")])
    def step(self):
        if self.host.tx or self.host.retry:
            c,w=self.host.peek()
            pkt=list(self.rx.feed(encode(c,w)))[0]
            damaged=self.fail_down and c in (0x48,8)
            if self.lib.inject(*((0xff,0) if damaged else pkt)):
                if damaged:self.fail_down=False
                self.host.sent()
        cmd=self.lib.execute(900)
        if cmd==-2:raise RuntimeError(self.summary())
        if cmd>=0:
            try:
                frame=bytearray(encode(cmd,self.stat(33)))
                if self.fail_up and cmd in (0x48,0x4a):
                    self.fail_up=False
                    frame[7]^=1
                self.host.consume(*list(self.tx.feed(frame,True))[0])
            except Exception:
                print(self.summary());raise
    def until(self,predicate,limit=35000):
        for _ in range(limit):
            if predicate(): return
            self.step()
        raise AssertionError("timeout "+self.summary()+" last events "+repr(self.host.events[-6:]))
