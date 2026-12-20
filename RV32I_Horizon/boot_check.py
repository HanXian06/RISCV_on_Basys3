"""Trace only the OS metadata handshake. No application install or disk writes."""
import argparse, sys, time
from pathlib import Path
root=Path(__file__).resolve().parents[1]/'RV32I_OS'
sys.path.insert(0,str(root/'Computer'))
from serialio import SerialPort
from link import Parser,encode,FIRST,PAGE
from time import monotonic

def trace(port, gap, duration):
    with (root/'Computer/memory.bin').open('rb') as f:
        f.seek(FIRST)
        page=f.read(PAGE)
    assert len(page)==PAGE
    frames=[encode(0x4a,FIRST)]+[encode(0x48,int.from_bytes(page[i:i+4],'little'))
                              for i in range(0,PAGE,4)]+[encode(0x40)]
    rx=Parser()
    start=monotonic()
    requested=sending=False
    sent=0
    due=0
    print('串口已打开，请按一次 CPU 复位键，松开后不要重复按。',flush=True)
    while monotonic()-start<duration:
        for cmd,value in rx.feed(port.read(),True):
            print(f'{monotonic()-start:.3f}s RX {cmd if cmd is None else hex(cmd)} {value:#010x}  TX {sent}/1026',flush=True)
            if cmd is None: return '收到校验错误帧'
            if cmd==0x3a:
                code=value&255
                if code==2: return 'BOOTED 内核就绪'
                if code==9: return f'PANIC 低24位 mcause={value>>8}, 已发送 {sent}/1026 帧'
                if code==10: return f'板端请求重传，序号 {value>>8}'
                return f'非启动控制帧 {code}'
            if cmd==0x4a and value==FIRST:
                if requested: return '重复请求目录页，请检查是否再次复位'
                requested=True
            elif cmd==0x40 and requested and not sending and not sent:
                sending=True
                due=monotonic()+.1
            else: return '非预期启动帧，停止发送'
        if sending and monotonic()>=due:
            port.write(frames[sent])
            sent+=1
            sending=sent<len(frames)
            due=monotonic()+gap/1000+.00002
        else: time.sleep(.00015)
    return f'超时，已发送 {sent}/1026 帧，接收缓冲剩余 {len(rx.buf)} 字节'

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('--port',default='COM3')
    ap.add_argument('--gap-ms',type=float,default=1)
    ap.add_argument('--seconds',type=float,default=60)
    a=ap.parse_args()
    p=SerialPort(a.port,4000000)
    try: print(trace(p,a.gap_ms,a.seconds))
    finally: p.close()

