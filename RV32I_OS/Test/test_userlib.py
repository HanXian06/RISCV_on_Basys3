"""运行用户库的两个示例。加 --compile 还会在独立目录测试从 C 源码打包。"""
import argparse
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from model import Machine, ROOT, Host


def build_sample(tmp):
    # 只复制用户需要的编译文件，不依赖已有 .a，也不改动用户自己的编译产物。
    kit = tmp / "user kit"
    shutil.copytree(ROOT/"UserLib", kit/"UserLib")
    (kit/"Tools").mkdir()
    shutil.copy(ROOT/"Tools/build.py", kit/"Tools/build.py")
    (tmp/"operations.c").write_text("""
int div7(int n) { return n / 7; }
int mod7(int n) { return n % 7; }
""", encoding="utf8")
    (tmp/"my app.c").write_text(r'''
#include "rv32.h"
int div7(int n);
int mod7(int n);
static unsigned initial = 17;
static char buf[192];
int main(void) {
    if (initial++ != 17 || buf[0]) return 1;
    if (os_printf("%d %u %x %s %c %%", (-2147483647-1), 4294967295u, 0xabcdu, "你好", 'A') < 0)
        return 2;
    memset(buf, 'x', sizeof buf - 1);
    if (os_printf("%s!", buf) != -1) return 3;
    if (os_printf("%s", buf) != 191) return 4;
    char *p = malloc(200);
    if (!p) return 5;
    memcpy(p, "abcd", 5);
    memmove(p+1, p, 5);
    if (strlen(p)!=5 || memcmp(p,"aabcd",6) || free(p)) return 6;
    yield();
    int value = 123;
    for (int i = 0; i < 6; ++i) {
        if (os_read_int(&value)) os_printf("%d %d %d", value, div7(value), mod7(value));
        else os_printf("invalid, kept %d", value);
    }
    return 0;
}
''', encoding="utf8")
    subprocess.run([sys.executable, "-B", str(kit/"Tools/build.py"),
                    "my app.c", "operations.c", "--name", "myapp"], cwd=tmp, check=True)
    for name in ["os", "sim_memory", "../outside"]:
        result = subprocess.run([sys.executable, "-B", str(kit/"Tools/build.py"),
                                 "my app.c", "--name", name], cwd=tmp, capture_output=True)
        assert result.returncode != 0, name
    return kit/"Build/myapp.rvp"


def test(compile_source):
    with tempfile.TemporaryDirectory(dir=ROOT/"Build") as d:
        tmp = Path(d)
        sample = build_sample(tmp) if compile_source else None
        host = Host(tmp/"memory.bin", lambda msg: None)
        try:
            m = Machine(host)
            m.until(lambda: host.ready)

            def install(i, file):
                host.install(i, file)
                m.until(lambda: not host.pending)
                assert host.events[-1] == (5, i)

            def run(i, *inputs, rc=0):
                first = len(host.lines)
                host.run(i)
                m.until(lambda: not host.pending)
                assert i in host.running
                for text in inputs:
                    m.until(lambda: host.wait_input)
                    host.respond(text)
                m.until(lambda: not host.running)
                code, arg = host.events[-1]
                assert code == 8 and arg >> 16 == rc, (arg, host.lines[first:])
                return [s.rstrip("\n") for s in host.lines[first:]]

            install(1, ROOT/"Build/calc.rvp")
            assert run(1, "-46340")[-1] == "-46340 的平方是 2147395600"
            assert run(1, "46341", rc=1)[-1] == "输入无效"
            assert run(1, "x", rc=1)[-1] == "输入无效"
            install(2, ROOT/"Build/counter.rvp")
            assert run(2) == ["这是第 1 次运行"]
            assert run(2) == ["这是第 2 次运行"]
            host.delete(2)
            m.until(lambda: not host.pending)
            install(2, ROOT/"Build/counter.rvp")
            assert run(2) == ["这是第 1 次运行"]
            print("PASS calc and counter, input checks, saved count and fresh start")
            if sample:
                install(3, sample)
                lines = run(3, " -2147483648 ", "2147483648", "-2147483649", "", "1x", "+2147483647")
                assert lines == ["-2147483648 4294967295 abcd 你好 A %", "x"*191,
                                 "-2147483648 -306783378 -2"] + ["invalid, kept -2147483648"]*4 + [
                                     "2147483647 306783378 1"], lines
                print("PASS external multi-file build, integer boundaries, memory, UTF-8, formatting and division")
            host.shutdown()
            m.until(lambda: not host.ready)
        finally:
            host.close()


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--compile", action="store_true")
    test(ap.parse_args().compile)
