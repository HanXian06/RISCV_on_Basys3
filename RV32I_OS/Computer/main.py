"""用 python Computer/main.py --sim 运行。接板时使用 --port COM5 --baud 12000000。"""
import argparse,queue,sys,time,threading
from pathlib import Path
from link import Host,Parser,encode
from serialio import SerialPort
ROOT=Path(__file__).resolve().parents[1]
HELP="""list                     查看已安装程序
load 1 hello             将 Build/hello.rvp 安装到编号 1
load 2 echo              安装交互程序，load 3 round 安装轮转程序
run 1                    从入口启动已安装程序
delete 1                 删除已退出的程序及其全部持久化数据，不可撤销
clear-data 1             清除全部持久化数据，保留已安装的程序，不可撤销
input 你好               将这一行交给正在等待输入的进程
status                   查看当前运行状态
shutdown                 写回持久数据，完成后关闭客户端
help                     显示帮助"""

def command(host,line):
    parts=line.strip().split(maxsplit=1)
    if not parts:return
    op=parts[0].lower()
    tail=parts[1] if len(parts)>1 else ""
    if op=="list":
        print("编号  只读页  镜像页  持久页")
        for row in host.disk.catalog(): print("%4d %7d %7d %7d"%row)
    elif op=="load":
        n,s=tail.split(maxsplit=1)
        path=Path(s.strip('"'))
        if not path.suffix: path=ROOT/"Build"/(path.name+".rvp")
        host.install(int(n),path)
    elif op=="run":host.run(int(tail))
    elif op=="delete":host.delete(int(tail))
    elif op=="clear-data":host.clear_data(int(tail))
    elif op=="input":host.respond(tail)
    elif op=="shutdown":host.shutdown()
    elif op=="status":
        print(f"就绪 {host.ready}  运行程序 {sorted(host.running)}  等待输入 {host.wait_input}  待发送帧 {len(host.tx)}")
    else:print(HELP)

def keyboard(q):
    for line in sys.stdin:q.put(line.rstrip("\r\n"))
    q.put(None)

def demo(host,m):
    m.until(lambda:host.ready)
    for i,name in enumerate(("hello","echo","round"),1):
        command(host,f"load {i} {name}")
        m.until(lambda:not host.pending)
    command(host,"run 1");m.until(lambda:not host.pending and not host.running)
    command(host,"run 2");m.until(lambda:host.wait_input)
    command(host,"run 3");m.until(lambda:"Tick\n" in host.lines)
    command(host,"input hello from PC");m.until(lambda:not host.running)
    command(host,"shutdown");m.until(lambda:not host.ready)
    print("DEMO PASS")

def main():
    ap=argparse.ArgumentParser(description="RV32I 控制台和 64 MiB 内存服务")
    mode=ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--sim",action="store_true",help="在本机运行机器码")
    mode.add_argument("--demo",action="store_true",help="独立临时磁盘，自动演示")
    mode.add_argument("--port",help="真实串口，例如 COM5")
    ap.add_argument("--baud",type=int,default=12000000)
    ap.add_argument("--gap-ms",type=float,default=1.0,help="电脑发送两帧之间的空闲毫秒数")
    ap.add_argument("--memory",type=Path)
    args=ap.parse_args()
    if args.baud<=0 or args.gap_ms<0: ap.error("波特率必须为正，间隔不能为负")
    if args.demo and args.memory:ap.error("demo 只用临时磁盘")
    if not args.port:
        sys.path.insert(0,str(ROOT/"Test"))
        from model import Machine
    if args.demo:
        import tempfile
        with tempfile.TemporaryDirectory(dir=ROOT/"Build") as d:
            host=Host(Path(d)/"demo.bin")
            try: demo(host,Machine(host))
            finally:host.close()
        return
    disk=args.memory or (ROOT/"Computer/memory.bin" if args.port else ROOT/"Build/sim_memory.bin")
    host=Host(disk)
    port=None
    try:
        print("模拟内存文件",disk)
        print(HELP)
        if args.port:
            port=SerialPort(args.port,args.baud)
            print("已打开串口，请复位开发板。")
            parser=Parser(); due=0
        else:
            model=Machine(host)
            model.until(lambda:host.ready)
        q=queue.Queue()
        threading.Thread(target=keyboard,args=(q,),daemon=True).start()
        eof=False
        while True:
            if port:
                for cmd,value in parser.feed(port.read(),True):host.consume(cmd,value)
                if (host.tx or host.retry) and time.monotonic()>=due:
                    port.write(encode(*host.peek()))
                    host.sent()
                    due=time.monotonic()+args.gap_ms/1000+80/args.baud
                else:time.sleep(0.00015)
            else:
                for _ in range(20):model.step()
                if not host.running and not host.pending:time.sleep(.005)
            if host.events and host.events[-1][0]==3: break
            if not host.pending and not q.empty():
                line=q.get()
                if line is None:eof=True
                else:
                    try:command(host,line)
                    except (ValueError,OSError) as e: print("命令未执行",e)
            if eof and not host.pending and not host.running and not host.tx:break
    finally:
        if port:port.close()
        host.close()
if __name__=="__main__":
    try:main()
    except KeyboardInterrupt: print("已断开，未请求系统关机。")
