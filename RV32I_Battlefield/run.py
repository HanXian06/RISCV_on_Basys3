import re, sys, time, tempfile, threading, argparse, webbrowser, json, secrets
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from time import perf_counter as now
BASE=Path(__file__).resolve().parent
OS=BASE.parent/"RV32I_OS"
sys.path[:0]=[str(OS/"Computer"),str(OS/"Test")]
from link import Host, Parser, encode
from serialio import SerialPort

class Front:
    def __init__(self,args):
        self.args=args
        self.status="等待复位" if args.port else "启动模拟器"
        self.stopped=self.error=False
        self.request=None
        self.result={}
    def snapshot(self):
        return dict(status=self.status,error=self.error,board=self.args.port,**self.result)

    def run(self):
        with tempfile.TemporaryDirectory(dir=BASE) as tmp:
            h=Host(Path(tmp)/'front.bin',lambda _:None)
            port=None
            try:
                if self.args.port:
                    try:
                        port=SerialPort(self.args.port,self.args.baud)
                    except PermissionError as exc:
                        raise RuntimeError(f"{self.args.port} 被占用或无访问权限，请关闭原 OS 控制台等串口工具后重试") from exc
                    except FileNotFoundError as exc:
                        raise RuntimeError(f"{self.args.port} 不在线，请检查 USB 连接后重新选择串口") from exc
                    parser=Parser()
                    due=0
                    print("串口已打开，请按开发板复位键。")
                else:
                    from model import Machine
                    machine=Machine(h)
                def pump():
                    if self.stopped: raise KeyboardInterrupt
                    nonlocal due
                    if port:
                        for cmd,val in parser.feed(port.read(),True): h.consume(cmd,val)
                        if (h.tx or h.retry) and now()>=due:
                            port.write(encode(*h.peek()))
                            h.sent()
                            due=now()+.001+80/self.args.baud
                        else: time.sleep(.0002)
                    else: machine.step()
                    for code,arg in h.events:
                        if code in (6,8): raise RuntimeError(f"OS 事件 {code} / {arg}")
                    h.events.clear()

                def wait(test,seconds=90):
                    end=now()+seconds
                    while not test():
                        pump()
                        if now()>end: raise TimeoutError(self.status+" 超时，请检查串口、波特率和复位")
                wait(lambda:h.ready,180)
                for op in ('install','run'):
                    for i in range(1,7):
                        self.status=("装载" if op=='install' else "启动")+f"进程 {i} / 6"
                        if op=='install': h.install(i,BASE/'squad.rvp')
                        else:
                            start_seq=h.txseq
                            h.run(i)
                        wait(lambda:h.pending is None)
                        if op=='run':
                            # RUN plus address, 1024 words and end, even if batched with STARTED.
                            wait(lambda: (h.txseq-start_seq)%16777216>=1027)
                            if port: time.sleep(.05)
                            else:
                                for _ in range(120): pump()

                seq=0
                def exchange(data):
                    nonlocal seq
                    seq+=1
                    token=chr(65+seq%26)
                    packet=token+''.join(chr(33+x) for x in data)
                    replies={}
                    deadline=now()+90
                    def complete():
                        for line in h.lines:
                            s=line.strip()
                            if len(s)!=26 or s[0]!=token or s[1] not in "012345":
                                raise RuntimeError("无效分队帧 "+repr(s))
                            replies[int(s[1])]=[ord(c)-33 for c in s[2:]]
                        h.lines.clear()
                        if len(replies)==6: return True
                        if h.wait_input:
                            h.respond(packet)
                            while h.tx or h.retry:
                                pump()
                                if now()>deadline: raise TimeoutError("UART TX")

                            if not port:
                                for _ in range(60): pump()
                        return False
                    wait(complete,20)
                    return sum((replies[i] for i in range(6)),[])
                self.status='六个分队已就绪'
                if self.args.test:
                    for step in range(30):
                        data=[step,1,0,0,0,2,5]+[20,20]*24+[23,20]*24
                        out=exchange(data)
                        assert len(out)==144
                        for i in range(48):
                            assert out[i*3]%6 in range(5)
                            assert out[i*3+1]==(24 if i<24 else 0)
                            assert 0<=out[i*3+2]<=7
                    data[6]=3
                    data[7:]=[0,0]*48
                    out=exchange(data)
                    assert all(out[3*i+1]==48 for i in range(48))
                    assert all(out[3*i]%6==3 for i in range(8))
                    print("PASS: six squads, 48 slots, targets, player orders, 31 rounds")
                    return
                while not self.stopped:
                    req=self.request
                    if req is None:
                        if port: pump()
                        else: time.sleep(.004)
                        continue
                    self.request=None
                    start=now()
                    result=exchange(req[1])
                    self.result=dict(seq=seq,session=req[0],orders=result,ms=round((now()-start)*1000,1))
            finally:
                if port: port.close()
                h.close()


def select_port():
    import winreg
    while True:
        try:
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"HARDWARE\DEVICEMAP\SERIALCOMM") as key:
                ports=sorted({winreg.EnumValue(key,i)[1].upper()
                              for i in range(winreg.QueryInfoKey(key)[1])})
        except FileNotFoundError:
            ports=[]
        if not ports:
            input("未发现串口，请接好开发板 USB 线并上电，按回车重新检测。")
            continue
        print("当前在线串口",", ".join(ports))
        default=ports[0] if len(ports)==1 else ""
        prompt=f"按回车使用 {default}，或输入串口名 " if default else "请输入开发板串口名 "
        port=input(prompt).strip().upper() or default
        if port.isdigit(): port="COM"+port
        if port in ports: return port
        print("该串口不在线，请重新选择。")

def main():
    ap=argparse.ArgumentParser()
    ap.add_argument('--port')
    ap.add_argument('--baud',type=int,default=4000000)
    ap.add_argument('--test',action='store_true')
    ap.add_argument('--no-browser',action='store_true')

    ap.add_argument('--board',action='store_true')
    args=ap.parse_args()
    if args.board:
        args.port=select_port()
        print(f"正在打开 {args.port}，请等串口打开后再复位。")
    front=Front(args)
    if args.test:
        if args.port: ap.error('自测只支持模拟模式')
        return front.run()
    url='/'+secrets.token_urlsafe(20)
    class UI(BaseHTTPRequestHandler):
        def log_message(self,*args): pass
        def reply(self,body,mime):
            self.send_response(200)
            self.send_header("Content-Type",mime+"; charset=utf-8")
            self.send_header("Cache-Control","no-store")
            self.send_header("Content-Length",str(len(body)))
            self.end_headers()
            try: self.wfile.write(body)
            except ConnectionError: pass
        def do_GET(self):
            if self.path!=url: return self.send_error(404)
            self.reply((BASE/'game.html').read_bytes(),'text/html')
        def do_POST(self):
            if self.path!=url or self.headers.get('Origin')!=origin: return self.send_error(403)
            size=int(self.headers.get('Content-Length',0))
            if not 0<size<1024: return self.send_error(400)
            data=json.loads(self.rfile.read(size))
            if data.get('cmd')=='stop': front.stopped=True
            orders=data.get('world')
            session=data.get('session')
            if isinstance(orders,list) and len(orders)==103 and all(type(v)==int and 0<=v<=90 for v in orders) and type(session)==int:
                front.request=(session,orders)
            self.reply(json.dumps(front.snapshot()).encode(),'application/json')
    server=ThreadingHTTPServer(('127.0.0.1',0),UI)
    origin='http://127.0.0.1:'+str(server.server_port)
    print(origin+url,flush=True)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    if not args.no_browser: webbrowser.open(origin+url)
    try: front.run()
    except Exception as e:
        front.error=True
        front.status=str(e)
        print("启动或运行失败",repr(e))
        for _ in range(1200):
            if front.stopped: break
            time.sleep(.1)
        raise
    finally: server.shutdown()

if __name__=='__main__':
    try: main()
    except KeyboardInterrupt: pass


