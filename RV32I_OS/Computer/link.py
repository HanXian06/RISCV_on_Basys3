"""电脑端只负责文件、串口和用户交互，页分配由板上内核决定。"""
import struct
from collections import deque
from pathlib import Path

SIZE = 64 << 20
PAGE = 4096
FIRST = 4 * PAGE
WRITE = 1 << 31

def encode(cmd, data=0):
    body = struct.pack("<BI",cmd,data)
    return b"\xaa\xaa"+body+bytes([sum(body)&255])

class Parser:
    def __init__(self):
        self.buf=bytearray()
        self.errors=0

    def feed(self,data,report_bad=False):
        self.buf.extend(data)
        while len(self.buf)>=8:
            if self.buf[:2]!=b"\xaa\xaa":
                del self.buf[0]
                continue
            if (sum(self.buf[2:7])&255)!=self.buf[7]:
                self.errors+=1
                del self.buf[:8]
                if report_bad:yield None,0
                continue
            packet=struct.unpack_from("<BI",self.buf,2)
            del self.buf[:8]
            yield packet

def image(path):
    raw=Path(path).read_bytes()
    if len(raw)<8: raise ValueError("缺少 RV5P 头")
    magic,ro,total,version=struct.unpack_from("<4sBBH",raw)
    if magic!=b"RV5P" or version!=1 or not 1<=ro<=total<=31 or len(raw)!=8+total*PAGE:
        raise ValueError("需要 Tools/build.py 生成的 .rvp 文件")
    return ro,total,raw[8:]

class Disk:
    def __init__(self,path):
        path=Path(path)
        if not path.exists():
            with path.open("xb") as f: f.truncate(SIZE)
        if path.stat().st_size!=SIZE: raise ValueError("已有内存文件不是 64 MiB，拒绝覆盖")
        self.file=path.open("r+b")
        self.addr=None
        self.staging=bytearray()

    def catalog(self):
        self.file.seek(FIRST+2048)
        data=self.file.read(2048)
        rows=[]
        for i in range(16):
            r=struct.unpack_from("<64H",data,128*i)
            if r[0]:
                rows.append((i+1,r[0],sum(bool(x) for x in r[1:32]),sum(bool(x) for x in r[32:])))
        return rows

    def packet(self,cmd,word,queue):
        if cmd==0x4a:
            a=word&~WRITE
            if self.addr is not None or a%PAGE or not FIRST<=a<=SIZE-PAGE:
                raise ValueError(f"错误或保留的页地址 {word:#x}")
            self.addr=a
            self.writing=bool(word&WRITE)
            self.staging.clear()
        elif self.addr is None:
            raise ValueError("未收到地址帧")
        elif cmd==0x48:
            if not self.writing or len(self.staging)>=PAGE: raise ValueError("意外的写数据")
            self.staging.extend(word.to_bytes(4,"little"))
        elif cmd==0x40:
            self.file.seek(self.addr)
            if self.writing:
                if len(self.staging)!=PAGE: raise ValueError("未收齐 4 KiB，原页保留")
                self.file.write(self.staging)
                self.file.flush()
            else:
                queue.append((0x4a,self.addr))
                queue.extend((0x48,x) for x, in struct.iter_unpack("<I",self.file.read(PAGE)))
                queue.append((0x40,0))
            self.addr=None
        else: raise ValueError("未知内存帧")

class Host:
    def __init__(self,path,log=print):
        self.disk=Disk(path)
        self.log=log
        self.tx=deque()
        self.retry=deque()
        self.history=deque(maxlen=256)
        self.txseq=self.rxseq=0
        self.lost=False
        self.events=[]
        self.lines=[]
        self.text=bytearray()
        self.wait_input=False
        self.pending=None
        self.package=None
        self.running=set()
        self.ready=False

    def close(self):
        self.disk.file.close()

    def control(self,cmd,value):
        if not self.ready or self.pending: raise ValueError("请等待系统就绪或前一命令完成")
        self.pending=cmd
        self.tx.append((cmd,value))

    def install(self,id,path):
        if not 1<=id<=16: raise ValueError("程序编号范围 1..16")
        ro,n,body=image(path)
        self.control(0x22,id|(ro<<8)|(n<<16))
        self.package=body

    def run(self,id):
        if not 1<=id<=16: raise ValueError("程序编号范围 1..16")
        self.control(0x21,id)

    def delete(self,id):
        if not 1<=id<=16: raise ValueError("程序编号范围 1..16")
        self.control(0x22,0x01000000|id)

    def clear_data(self,id):
        if not 1<=id<=16: raise ValueError("程序编号范围 1..16")
        self.control(0x22,0x02000000|id)

    def shutdown(self):
        self.control(0x24,0)

    def respond(self,text):
        if not self.wait_input: raise ValueError("当前没有程序请求输入")
        raw=text.encode("utf8")
        if len(raw)>127 or b"\0" in raw: raise ValueError("请输入不超过 127 字节的非 NUL 文本")
        raw+=b"\0"*(-len(raw)%4)
        self.tx.extend((0x38,n) for n, in struct.iter_unpack("<I",raw))
        self.tx.append((0x30,0))
        self.wait_input=False

    def peek(self):
        return self.retry[0] if self.retry else self.tx[0]

    def sent(self):
        if self.retry:
            self.retry.popleft()
        else:
            self.history.append(self.tx.popleft())
            self.txseq=(self.txseq+1)&0xffffff

    def consume(self,cmd,word):
        if cmd is None:
            self.lost=True
            self.retry.appendleft((0x21,0xfd000000|self.rxseq))
            self.log(f"校验失败，请求从第 {self.rxseq} 帧重新发送")
            return
        if cmd==0x3a and (word&255)==10:
            seq=word>>8
            count=(self.txseq-seq)&0xffffff
            if count>len(self.history):raise RuntimeError("超出 256 帧的回放范围")
            self.retry.clear()
            self.retry.append((0x21,0xfe000000|seq))
            if count:self.retry.extend(list(self.history)[-count:])
            self.log(f"电脑重发 {count} 帧")
            return
        if cmd==0x3a and (word&255)==11:
            if word>>8==self.rxseq:self.lost=False
            return
        if self.lost:return
        self.rxseq=(self.rxseq+1)&0xffffff
        if cmd in (0x4a,0x48,0x40):
            self.disk.packet(cmd,word,self.tx)
        elif cmd==0x38:
            self.text.extend(word.to_bytes(4,"little").rstrip(b"\0"))
        elif cmd==0x30:
            line=self.text.decode("utf8",errors="replace")
            self.text.clear()
            self.lines.append(line)
            self.log(line.rstrip("\n"))
        elif cmd==0x3a:
            code,arg=word&255,word>>8
            self.events.append((code,arg))
            if code==1:
                self.wait_input=True
                self.log("程序请求输入，请键入 input 文本")
            elif code==2:
                self.ready=True
                self.log("内核就绪，可以 load 或 run")
            elif code==3:
                self.ready=False
                self.pending=None
                self.log("写回完成，CPU 等待复位")
            elif code==4:
                if not self.package: raise ValueError("没有待安装程序")
                page=self.package[arg*PAGE:(arg+1)*PAGE]
                if len(page)!=PAGE: raise ValueError("安装页序号错误")
                self.tx.extend((0x08,x) for x, in struct.iter_unpack("<I",page))
                self.tx.append((0,0))
            elif code in (5,6,12,13):
                deleting=self.pending==0x22 and self.package is None
                self.pending=None
                self.package=None
                if code==12:
                    self.log(f"程序 {arg} 已删除，持久化数据已清除")
                elif code==13:
                    self.log(f"程序 {arg} 的持久化数据已清除，程序已保留")
                elif code==6 and deleting:
                    self.log(f"操作被拒绝，请确认程序 {arg} 已安装且已退出，并使用新版内核")
                else:
                    self.log(f"程序 {arg} 已安装" if code==5 else f"请求被拒绝，编号 {arg}")
            elif code==7:
                self.running.add(arg>>8)
                self.pending=None
                self.log(f"启动程序 {arg>>8}，进程 {arg&255}")
            elif code==8:
                id=(arg>>8)&255
                self.running.discard(id)
                self.log(f"程序 {id} 退出，进程 {arg&255}，状态 {arg>>16}")
            elif code==9:
                self.ready=False
                raise RuntimeError(f"内核停止，原因字段 {arg}，检查串口和复位映射")
        else: raise ValueError(f"未知命令 {cmd:#x}")
