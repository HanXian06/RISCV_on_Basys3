"""实际执行 Build/os.bin。模拟磁盘在临时目录，不访问用户 memory.bin。"""
from model import Machine,ROOT,Host
from link import encode,Parser,SIZE,FIRST
import tempfile,pathlib

def test():
    with tempfile.TemporaryDirectory(dir=ROOT/"Build") as d:
        disk=pathlib.Path(d)/"memory.bin"
        with disk.open("wb") as f:
            f.write(b"Z"*FIRST)
            f.truncate(SIZE)
        parser=Parser()
        bad=bytearray(encode(0x38,1));bad[-1]^=1
        assert not list(parser.feed(bad))
        assert list(parser.feed(encode(0x38,0x12345678)))==[(0x38,0x12345678)]
        assert parser.errors==1
        host=Host(disk,lambda m:None)
        try:
            try: host.disk.packet(0x4a,0x80001000,host.tx)
            except ValueError: pass
            else:raise AssertionError("reserved address accepted")
            m=Machine(host)
            m.fail_up=m.fail_down=True
            m.until(lambda:host.ready)
            assert not m.fail_up and not m.fail_down
            print("PASS boot, frame recovery in both directions and memory protection")
            names=["hello","echo","round","persist","protect","globals","swap"]
            for i,name in enumerate(names,1):
                host.install(i,ROOT/f"Build/{name}.rvp")
                m.until(lambda:not host.pending)
                assert host.events[-1]==(5,i),host.events[-1]
            assert len(host.disk.catalog())==len(names) and not host.running
            print("PASS seven installations, no automatic start")
            def start(n):
                host.run(n)
                m.until(lambda:not host.pending)
                assert n in host.running,host.events[-1]
            def wait(n,rc=0):
                m.until(lambda:n not in host.running,110000)
                e=next(a for c,a in reversed(host.events) if c==8 and ((a>>8)&255)==n)
                assert (e>>16)==rc,(n,e>>16,host.lines)
            start(1);wait(1)
            assert host.lines[-1]=="Hello from RV32I!\n"
            assert m.stat(25)>0
            print("PASS hello, first instruction fault and exit")
            start(2);m.until(lambda:host.wait_input)
            start(3);m.until(lambda:host.lines[-1]=="Tick\n")
            host.respond("hello 进程")
            wait(2);wait(3)
            assert host.lines.count("Tick\n")==5 and "hello 进程\n" in host.lines
            assert m.stat(36)>0
            print("PASS blocking input, scheduling, 5 prints and timer",m.stat(36))
            host.install(8,ROOT/"Build/round.rvp")
            m.until(lambda:not host.pending)
            before=m.stat(37)
            start(3);start(8)
            wait(3);wait(8)
            assert host.lines.count("Tick\n")==15 and m.stat(37)-before>=4
            print("PASS two parallel writers and task switches",m.stat(37)-before)
            start(5);wait(5,28)
            for _ in range(2): start(6);wait(6)
            print("PASS write protection, initialized data, zeroed BSS")
            start(7);wait(7)
            assert host.lines[-1]=="swap OK\n"
            print("PASS swap 30 pages with 26 available frames")
            start(4);wait(4)
            assert host.lines[-1]=="saved\n"
            for _ in range(33):start(1);wait(1)
            ids=[n&255 for c,n in host.events if c==7]
            assert len(set(ids))==31 and 0 not in ids
            print("PASS ASID wrap",len(ids),"starts")
            host.shutdown();m.until(lambda:not host.ready)
            assert host.events[-1]==(3,0)
        finally:
            host.close()
        host=Host(disk,lambda s:None)
        try:
            m=Machine(host)
            m.until(lambda:host.ready)
            start(4);wait(4)
            assert host.lines==["persist OK\n"]
            host.shutdown();m.until(lambda:not host.ready)
            with disk.open("rb") as f:assert f.read(FIRST)==b"Z"*FIRST
            print("PASS persistence, reboot, shutdown and reserved pages")
        finally:host.close()
if __name__=="__main__":test()
