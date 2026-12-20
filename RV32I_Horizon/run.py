import hashlib, re, sys, time, tempfile, threading, argparse, webbrowser, json, secrets
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from time import perf_counter as now
BASE=Path(__file__).resolve().parent
OS=BASE.parent/"RV32I_OS"
sys.path[:0]=[str(OS/"Computer"),str(OS/"Test")]
from link import Host, Parser, encode
from serialio import SerialPort

def nearby(stream,d,behind=0):
    # Both P5 and P6 send a periodic spatial pattern. Resolve it at each car's
    # absolute distance, including cars that are kilometres apart.
    origin,spacing,lanes=stream[:3]
    index=max(0,(d-behind-origin+spacing-1)//spacing)
    return origin+index*spacing,10*((lanes>>(3*(index%6)))&7)-25,index

class Race:
    def __init__(self,args):
        self.args=args
        self.keys=32
        self.commands=[]
        self.status="等待开发板复位" if args.port else "启动 RV32I 模拟器"
        self.cars=[]
        self.traffic=self.items=None
        self.rain=0
        self.duration=self.requested=60
        self.previous=[0]*4
        self.collisions=[-1]*4
        self.tick=0
        self.round_ms=0
        self.passed=None
        self.paused=True
        self.result=None
        self.last=0
        self.finished=False
        self.serial=0
        self.error=False
        self.stopped=False
        self.history={}
        self.record=BASE/("times-"+hashlib.sha256(b''.join((BASE/f'{n}.rvp').read_bytes() for n in ('race','traffic','events'))).hexdigest()[:12]+f"-{args.baud}.json")
        if args.port and self.record.exists():
            self.history=json.loads(self.record.read_text())

    def snapshot(self):
        traffic=item=None
        if self.cars:
            d=self.cars[0][0]
            a,b,n=nearby(self.traffic,d,1152)
            traffic=[a,b,self.traffic[3],n]
            a,b,n=nearby(self.items,d+1)
            item=[a,b,(self.items[3]>>(n%4))&1]
        return dict(status=self.status,cars=self.cars,traffic=traffic,item=item,rain=self.rain,duration=self.duration,tick=self.tick,paused=self.paused,round_ms=self.round_ms,passed=self.passed,
                    result=self.result,board=self.args.port,finished=self.finished,error=self.error,history=self.history,mhz=self.args.mhz)

    def run(self):
        with tempfile.TemporaryDirectory(dir=BASE) as tmp:
            h=Host(Path(tmp)/'race.bin',lambda _:None)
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
                        if op=='install': h.install(i,BASE/({5:'traffic.rvp',6:'events.rvp'}.get(i,'race.rvp')))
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

                def exchange(action,keys):
                    token=chr(65+self.serial%26)
                    self.serial+=1
                    # Two printable bytes per car: occupied lanes and nearest close rival.
                    busy=[0]*4
                    obstacles=[0]*4
                    impacts=turbo=shield=0
                    if action=='R':
                        self.previous=[0]*4
                        self.collisions=[-1]*4
                    for i,(d,x,speed,*_) in enumerate(self.cars if action=='D' else []):
                        vd,vx,n=nearby(self.traffic,d,240)
                        delta=vd-d
                        if -240<delta<310 and speed>self.traffic[3] and abs(x-vx)<8 and self.collisions[i]!=n:
                            impacts|=1<<i
                            self.collisions[i]=n
                        at,lane,k=nearby(self.items,self.previous[i]+1)
                        if at<=d and abs(x-lane)<=5:
                            if (self.items[3]>>(k%4))&1: turbo|=1<<i
                            else: shield|=1<<i
                        self.previous[i]=d
                        actors=self.cars+[[vd,vx,0,0,0,vx]]
                        close=[]
                        for j,(other,y,_,_,_,target,*_) in enumerate(actors):
                            if i==j: continue
                            delta=other-d
                            if -500<delta<(2500 if j==4 else 1450):
                                for lane in range(6):
                                    mid=10*lane-25
                                    if abs(mid-y)<8 or mid==target: busy[i]|=1<<lane
                            if (0<delta<360 or (delta==0 and j<i)) and abs(x-y)<9:
                                close.append((delta,y))
                        if close: obstacles[i]=33+min(close)[1]
                    packet=token+action+chr(33+keys)+''.join(chr(33+n) for n in busy+obstacles)
                    packet+=''.join(chr(33+n) for n in (impacts,self.rain,turbo,shield))
                    replies={}
                    deadline=now()+90
                    def complete():
                        for line in h.lines:
                            s=line.strip()
                            if len(s)<3 or len(s)!=(11 if action=='B' else 22 if s[1] in '45' else 26) or s[0]!=action or s[2]!=token:
                                raise ValueError("无效的赛车回包 "+repr(s))
                            i=int(s[1])
                            if action=='B': replies[i]=s[3:]
                            elif i==4:
                                replies[i]=[int(s[3:11],16),int(s[11:15],16),int(s[17:22],16),int(s[15:17],16)]
                            elif i==5:
                                replies[i]=[int(s[3:11],16),int(s[11:15],16),int(s[16:21],16),int(s[21],16),int(s[15],16)]
                            else:
                                replies[i]=[int(s[3:11],16),int(s[11:13],16)-32,int(s[13:16],16),
                                            int(s[16:18],16),int(s[18:20],16),int(s[20:22],16)-32,
                                            int(s[22])-2,int(s[23])-2,int(s[24:26],16)]
                        h.lines.clear()
                        if len(replies)==6: return True
                        if h.wait_input:
                            h.respond(packet)
                            while h.tx or h.retry:
                                pump()
                                if now()>deadline: raise TimeoutError("UART TX")

                            if not port:
                                for _ in range(60): pump()
                            if action=='B':
                                wait(lambda: bool(h.lines),10)
                        return False
                    wait(complete)
                    if action!="B":
                        self.traffic,self.items=replies[4],replies[5]
                        self.rain=self.items[4]
                    return [replies[i] for i in range(4)]

                self.cars=exchange('R',0)
                self.status='就绪'
                if self.args.test:
                    print(self.cars)
                    assert [p[1] for p in self.cars]==[-15,-5,5,15]
                    for _ in range(8): self.cars=exchange('D',22)
                    print(self.cars)
                    assert self.cars[0][1]>-15
                    assert exchange('B',0)==['c2ebb3c3','3a94f781','b94610a7','d227d950']
                    for _ in range(85): self.cars=exchange('D',22)
                    assert self.cars[0][1]>=25
                    self.cars=exchange('R',0)
                    for _ in range(160): self.cars=exchange('D',8)
                    assert self.rain and self.cars[0][0]==0 and min(p[0] for p in self.cars[1:])>7560
                    print("stopped gap (m)",max(p[0] for p in self.cars)/72)
                    # Inject identical world coordinates to exercise both outcomes.
                    distances=[]
                    for shield in (False,True):
                        self.cars=exchange('R',0)
                        for _ in range(30): self.cars=exchange('D',4)
                        d=self.cars[0][0]
                        self.items=[d,14400,1,0,0] if shield else self.items
                        self.cars=exchange('D',4)
                        assert self.cars[0][8]==(32 if shield else 0)
                        start=self.cars[0][0]
                        self.traffic=[start+120,23040,1,90]
                        self.cars=exchange('D',4)
                        assert self.cars[0][8]==(0 if shield else 19)
                        for _ in range(19): self.cars=exchange('D',4)
                        distances.append(self.cars[0][0]-start)
                        if not shield: assert self.cars[0][2:4]==[0,0]
                    print("impact travel (m)",[d/72 for d in distances])
                    assert distances[0]==0 and distances[1]>0
                    self.cars=exchange('R',0)
                    for _ in range(25): self.cars=exchange('D',4)
                    self.items=[self.cars[0][0],14400,1,1,0]
                    self.cars=exchange('D',4)
                    assert self.cars[0][8]&64
                    tracks=[]
                    for correct in (False,True):
                        self.cars=exchange('R',0)
                        while self.cars[0][6]==0: self.cars=exchange('D',4)
                        initial=self.cars[0][:3]
                        for step in range(15):
                            self.cars=exchange('D',6 if correct and step%4==0 else 4)
                        tracks.append((initial,self.cars[0][1]))
                    print("right bend",tracks)
                    assert tracks[0][0]==tracks[1][0]
                    assert tracks[0][1]<tracks[0][0][1] and tracks[1][1]>tracks[0][1]
                    self.cars=exchange('R',0)
                    assert self.traffic[0]==7200 and not self.rain
                    passes=0
                    lanes=set()
                    changes=[0]*4
                    for k in range(1000):
                        old=self.cars
                        self.cars=exchange('D',32)
                        for i,p in enumerate(self.cars):
                            lanes.add(p[1])
                            changes[i]+=int(p[5]!=old[i][5])
                            passes+=sum(old[i][0]<old[j][0] and p[0]>q[0] for j,q in enumerate(self.cars))
                        if max(p[0] for p in self.cars)>=144000:break
                    print(k,self.cars,self.traffic)
                    print("lane changes",changes,"passes",passes)
                    assert self.traffic[0]==7200+90*(k+1)
                    assert min(changes)>0 and passes>0 and set(range(-25,26,10))<=lanes
                    assert k<999 and min(p[0] for p in self.cars)>0
                    return
                while not self.stopped:
                    cmd=self.commands.pop(0) if self.commands else ''
                    if cmd=='go' and (not self.tick or self.finished): self.duration=self.requested
                    if cmd=='bench':
                        self.paused=True
                        self.status='四进程计时中'
                        start=now()
                        hashes=exchange('B',0)
                        ms=round((now()-start)*1000,2)
                        if port and self.args.mhz and ''.join(hashes)=='c2ebb3c33a94f781b94610a7d227d950':
                            self.history={**self.history,str(self.args.mhz):ms}
                            self.record.write_text(json.dumps(self.history))
                        self.result=[ms,hashes]
                        self.status='测试完成'
                    elif cmd=='reset' or (cmd=='go' and self.finished):
                        self.cars=exchange('R',0)
                        self.finished=False
                        self.tick=0
                        self.passed=None
                        self.round_ms=0
                        self.paused=cmd!='go'
                        self.status='就绪'
                    elif cmd=='go': self.paused=False
                    elif cmd=='pause' or now()-self.last>1: self.paused=True
                    if self.paused:
                        time.sleep(.01)
                        continue
                    start=now()
                    old=self.cars
                    self.cars=exchange('D',self.keys)
                    self.round_ms=round(1000*(now()-start),1)
                    self.tick+=1
                    for i,p in enumerate(self.cars):
                        for j,q in enumerate(self.cars):
                            if old[i][0]<old[j][0] and p[0]>q[0]:
                                self.passed=[self.tick,i,j]
                    self.finished=(self.tick>=20*self.duration if self.duration else max(p[0] for p in self.cars)>=144000)
                    self.paused=self.finished
                    self.status='冲线' if self.finished else '竞速中'
                    time.sleep(max(0,.05-(now()-start)))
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
    ap.add_argument('--mhz',type=int,choices=(50,100))
    ap.add_argument('--board',action='store_true')
    args=ap.parse_args()
    if args.board:
        args.port=select_port()
        label=input("CPU 主频（50 或 100 MHz，不确定直接回车） ").strip()
        if label in ("50","100"): args.mhz=int(label)
        print(f"正在打开 {args.port}，请等串口打开后再复位。")
    race=Race(args)
    if args.test:
        if args.port: ap.error('自测只支持模拟模式')
        return race.run()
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
            if not 0<size<128: return self.send_error(400)
            data=json.loads(self.rfile.read(size))
            if data.get('cmd')=='stop': race.stopped=True
            race.keys=int(data['keys'])&63
            if data.get('cmd')=='go':
                duration=data.get('duration',60)
                if isinstance(duration,int) and 0<=duration<=3600: race.requested=duration
            race.last=now()
            if data.get('cmd') in ('pause','go','bench','reset') and len(race.commands)<3:
                race.commands.append(data['cmd'])
            self.reply(json.dumps(race.snapshot()).encode(),'application/json')
    server=ThreadingHTTPServer(('127.0.0.1',0),UI)
    origin='http://127.0.0.1:'+str(server.server_port)
    print(origin+url,flush=True)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    if not args.no_browser: webbrowser.open(origin+url)
    try: race.run()
    except Exception as e:
        race.error=True
        race.status=str(e)
        print("启动或运行失败",repr(e))
        for _ in range(1200):
            if race.stopped: break
            time.sleep(.1)
        raise
    finally: server.shutdown()

if __name__=='__main__':
    try: main()
    except KeyboardInterrupt: pass

