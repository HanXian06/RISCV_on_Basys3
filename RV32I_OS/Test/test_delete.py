"""用真实内核镜像检查删除、回收、重启和同编号重装。"""
from pathlib import Path
import struct
import tempfile
from model import Machine, ROOT, Host
from link import FIRST, PAGE, SIZE
from main import command


def test():
    with tempfile.TemporaryDirectory(dir=ROOT / "Build") as tmp:
        path = Path(tmp) / "memory.bin"
        with path.open("wb") as f:
            f.write(b"Z" * FIRST)
            f.truncate(SIZE)

        def ctrl(line, result):
            command(h, line)
            m.until(lambda: not h.pending)
            assert h.events[-1] == result, (line, h.events[-1])

        def start(n):
            command(h, f"run {n}")
            m.until(lambda: not h.pending)
            assert n in h.running

        def finished(n, text):
            m.until(lambda: n not in h.running)
            assert h.events[-1][0] == 8 and h.events[-1][1] >> 16 == 0
            assert h.lines[-1] == text + "\n", h.lines

        def meta():
            f = h.disk.file
            f.seek(FIRST)
            return f.read(PAGE)

        def row(data, i):
            return struct.unpack_from("<64H", data, 2048 + (i-1)*128)

        def used(data):
            return {n for n in range(16384) if data[n//8] & (1 << (n % 8))}

        h = Host(path, lambda s: None)
        try:
            m = Machine(h)
            m.until(lambda: h.ready)
            for n in (0, 17):
                try:
                    h.delete(n)
                except ValueError:
                    pass
                else:
                    raise AssertionError("invalid id accepted")
            ctrl("delete 1", (6, 1))
            ctrl("clear-data 1", (6, 1))
            for i, name in [(1, "persist"), (16, "persist"), (2, "echo"), (3, "globals")]:
                ctrl(f"load {i} {name}", (5, i))
            for i in (1, 16):
                start(i)
                finished(i, "saved")
            start(2)
            m.until(lambda: h.wait_input)
            before = meta()
            ctrl("delete 2", (6, 2))
            ctrl("clear-data 2", (6, 2))
            for arg in (0x01000000, 0x01000011, 0x01010101, 0x02010101, 0x03000001):
                h.control(0x22, arg)
                m.until(lambda: not h.pending)
                assert h.events[-1] == (6, arg & 255)
            assert meta() == before and h.wait_input
            # 其他程序仍在等输入。破坏一帧，验证重传后只删除指定程序。
            m.fail_up = True
            ctrl("delete 1", (12, 1))
            after = meta()
            assert not m.fail_up and not any(row(after, 1))
            assert row(before, 1)[32] and row(before, 1)[1]
            assert used(after) == used(before) - (set(row(before, 1)[1:]) - {0})
            assert after[2176:] == before[2176:]
            assert h.wait_input and h.running == {2}
            h.respond("still running")
            finished(2, "still running")
            ctrl("delete 1", (6, 1))
            ctrl("run 1", (6, 1))
            print("PASS invalid commands, busy program, retransmission, image and data reclamation")
            ctrl("shutdown", (3, 0))
        finally:
            h.close()

        h = Host(path, lambda s: None)
        try:
            m = Machine(h)
            m.until(lambda: h.ready)
            assert [r[0] for r in h.disk.catalog()] == [2, 3, 16]
            ctrl("run 1", (6, 1))
            start(16)
            finished(16, "persist OK")
            ctrl("load 1 persist", (5, 1))
            assert row(meta(), 1)[1] == row(before, 1)[1]
            start(1)
            finished(1, "saved")
            assert row(meta(), 1)[32] == row(before, 1)[32]
            saved = meta()
            ctrl("clear-data 16", (13, 16))
            assert row(meta(), 16)[:32] == row(saved, 16)[:32]
            assert not any(row(meta(), 16)[32:])
            assert used(meta()) == used(saved) - {row(saved, 16)[32]}
            ctrl("clear-data 16", (13, 16))
            start(16)
            finished(16, "saved")
            start(1)
            finished(1, "persist OK")
            print("PASS clear-data keeps installation, resets only the selected program")
            after = meta()
            ctrl("delete 3", (12, 3))
            assert used(meta()) == used(after) - (set(row(after, 3)[1:]) - {0})
            for n in (1, 2, 16):
                ctrl(f"delete {n}", (12, n))
            assert used(meta()) == set(range(5)) and not any(meta()[2048:])
            ctrl("shutdown", (3, 0))
            with path.open("rb") as f:
                assert f.read(FIRST) == b"Z" * FIRST
            print("PASS reboot, unrelated save, fresh reinstall, page reuse and reserved pages")
        finally:
            h.close()


if __name__ == "__main__":
    test()
