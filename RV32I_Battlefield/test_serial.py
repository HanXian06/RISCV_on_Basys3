"""Exercise the UART code path against the project's RV32I simulator, without hardware."""
import argparse
import tempfile
from pathlib import Path
import run
from model import Machine
from link import Host, Parser, encode

class LoopPort:
    def __init__(self,name,baud):
        self.tmp=tempfile.TemporaryDirectory(dir=run.BASE)
        self.peer=Host(Path(self.tmp.name)/'loop.bin',lambda _:None)
        self.rx=bytearray()
        self.peer.consume=lambda cmd,val:self.rx.extend(encode(cmd,val))
        self.machine=Machine(self.peer)
        self.parser=Parser()
    def write(self,data):
        self.peer.tx.extend(self.parser.feed(data))
    def read(self):
        for _ in range(9): self.machine.step()
        data=bytes(self.rx)
        self.rx.clear()
        return data
    def close(self):
        self.peer.close()
        self.tmp.cleanup()

if __name__=='__main__':
    run.SerialPort=LoopPort
    # Advance a virtual transport clock to skip the inter-frame sleep.
    import itertools
    counter=itertools.count()
    run.now=lambda:next(counter)*.0011
    run.time.sleep=lambda _:None
    run.Front(argparse.Namespace(port='loop',baud=4000000,mhz=None,test=True)).run()
