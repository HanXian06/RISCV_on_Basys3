"""同步串口，Windows 用系统 API，其他平台可选 pyserial。"""
import os

class SerialPort:
    def __init__(self,name,baud):
        if os.name!="nt":
            import serial
            self.port=serial.Serial(name,baudrate=baud,timeout=0,write_timeout=2)
            return
        import ctypes as c
        from ctypes import wintypes as w
        self.c=c
        self.k=k=c.WinDLL("kernel32",use_last_error=True)
        class DCB(c.Structure):
            _fields_=[("length",w.DWORD),("baud",w.DWORD),("flags",w.DWORD),
                      ("reserved",w.WORD),("xon",w.WORD),("xoff",w.WORD),
                      ("bytes",w.BYTE),("parity",w.BYTE),("stop",w.BYTE),
                      ("chars",c.c_char*5),("reserved1",w.WORD)]
        class Timeouts(c.Structure):
            _fields_=[(x,w.DWORD) for x in ("interval","read_mul","read","write_mul","write")]
        k.CreateFileW.argtypes=[w.LPCWSTR,w.DWORD,w.DWORD,c.c_void_p,w.DWORD,w.DWORD,w.HANDLE]
        k.CreateFileW.restype=w.HANDLE
        k.CloseHandle.argtypes=[w.HANDLE]
        for fn in (k.GetCommState,k.SetCommState,k.SetCommTimeouts):
            fn.argtypes=[w.HANDLE,c.c_void_p]
        for fn in (k.ReadFile,k.WriteFile):
            fn.argtypes=[w.HANDLE,c.c_void_p,w.DWORD,c.POINTER(w.DWORD),c.c_void_p]
        if not name.upper().startswith("COM") or not name[3:].isdigit():
            raise ValueError("Windows 串口名示例 COM5")
        self.h=k.CreateFileW("\\\\.\\"+name,0xc0000000,0,None,3,0,None)
        if self.h==c.c_void_p(-1).value:raise c.WinError(c.get_last_error())
        try:
            state=DCB();state.length=c.sizeof(state)
            self.check(k.GetCommState(self.h,c.byref(state)))
            state.baud=baud;state.flags=1;state.bytes=8;state.parity=0;state.stop=0
            self.check(k.SetCommState(self.h,c.byref(state)))
            self.check(k.SetCommTimeouts(self.h,c.byref(Timeouts(0xffffffff,0,0,0,2000))))
        except Exception:
            self.close()
            raise
    def check(self,ok):
        if not ok: raise self.c.WinError(self.c.get_last_error())
    def read(self):
        if os.name!="nt": return self.port.read(4096)
        c=self.c
        buf=c.create_string_buffer(4096)
        n=c.c_ulong()
        self.check(self.k.ReadFile(self.h,buf,4096,c.byref(n),None))
        return buf.raw[:n.value]
    def write(self,pkt):
        if os.name!="nt": n=self.port.write(pkt)
        else:
            c=self.c
            count=c.c_ulong()
            buf=c.create_string_buffer(pkt,len(pkt))
            self.check(self.k.WriteFile(self.h,buf,len(pkt),c.byref(count),None))
            n=count.value
        if n!=len(pkt):raise IOError("串口写入不完整")
    def close(self):
        if os.name=="nt": self.k.CloseHandle(self.h)
        else: self.port.close()
