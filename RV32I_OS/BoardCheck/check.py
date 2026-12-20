"""只测试启动握手，不打开实际存档。电脑按需返回一页空目录。"""
import sys
from pathlib import Path
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "Computer"))
from serialio import SerialPort
from link import Parser, encode


def probe(port, log, timeout=25):
    parser = Parser()
    seen = request = replied = False
    log("串口已打开。现在按住 U18 约半秒再松开一次，等待结果。")
    log("预期先收到 AA AA 4A 00 40 00 00 8A 和 AA AA 40 00 00 00 00 40")
    limit = time.monotonic() + timeout
    total = 0
    while time.monotonic() < limit:
        data = port.read()
        if not data:
            time.sleep(.001)
            continue
        if not seen:
            seen = True
            limit = time.monotonic() + 8
        if total < 128:
            log("板→电脑 " + data[:128-total].hex(" ").upper())
        total += len(data)
        for cmd, word in parser.feed(data, True):
            if cmd is None:
                log("校验错误，检查波特率和串口信号。")
            elif (cmd, word) == (0x4a, 0x4000):
                request = True
                log("已识别读取 0x4000 的请求。")
            elif (cmd, word) == (0x40, 0) and request:
                request = False
                log("收到读请求结束帧，开始返回测试用空目录。")
                port.write(encode(0x4a, 0x4000))
                for i in range(1024):
                    time.sleep(.002)
                    port.write(encode(0x48, 0))
                time.sleep(.002)
                port.write(encode(0x40, 0))
                log("电脑→板 已发完 1026 帧。")
                replied = True
                limit = time.monotonic() + 6
            elif (cmd, word) == (0x3a, 2):
                log("通过。收到内核就绪通知。关闭本窗口，用 start_COM6.cmd 启动后再复位一次。")
                return True
            elif cmd == 0x3a and word & 255 == 9:
                log(f"内核停机，原因字段 {word >> 8:#x}。")
                return False
            elif cmd == 0x3a and word & 255 == 10:
                log(f"板端要求从第 {word >> 8} 帧重发，检查 LD7。")
                return False
            else:
                log(f"其他帧 CMD={cmd:02X} DATA={word:08X}")
    if not seen:
        log("电脑没有收到任何字节。")
    elif not replied:
        log(f"共收到 {total} 字节，但没有识别到完整读目录请求。")
    else:
        log("已发送空目录，尚未收到就绪通知。")
        return False
    # 0x55 不含 AA AA 帧头，不发送安装、启动或写入命令。
    log("反向测试：发送 8 个 55 字节，请看 LD3 是否亮起。")
    port.write(b"\x55"*8)
    time.sleep(.1)
    return False


def main():
    name = sys.argv[1] if len(sys.argv) > 1 else "COM6"
    with (HERE / "boot.log").open("w", encoding="utf8") as f:
        start = time.monotonic()
        def log(line):
            line = f"{time.monotonic()-start:6.2f}s  {line}"
            print(line, flush=True)
            print(line, file=f, flush=True)
        log(f"{name}  1000000 baud  8N1    此次测试只使用空目录。")
        try:
            p = SerialPort(name, 1_000_000)
            try:
                probe(p, log)
            finally:
                p.close()
        except OSError as err:
            log(f"串口访问失败 {err}。先关闭占用该端口的串口软件或 Python 窗口，再重试。")
        log("本次测试已结束。日志保存在 BoardCheck/boot.log。")


if __name__ == "__main__":
    main()
