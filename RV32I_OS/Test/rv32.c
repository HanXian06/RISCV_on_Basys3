// 工程专用 RV32I 指令级测试机。只模拟当前使用的 CSR、TLB、MMIO。
// 不模拟流水线或串口电平。CPU 和电脑之间走与真实串口相同的命令字。
#include <stdint.h>
#include <string.h>
#ifdef _WIN32
#define API __declspec(dllexport)
#else
#define API
#endif
typedef uint32_t U;
typedef int32_t S;
static U r[32],csr[4096],pc,kernel,slot[9],age[9],evicted;
static uint8_t ram[131072];
static U rx,tx,cmd,delay,timer,clocking,last_io,steps,faults[32],ticks,changes,lastid;
static U pending,err,trace[32],min_sp;
#define STATUS csr[0x7c0]
#define MASK csr[0x7c2]
#define V 0x80000000u
API void reset_chip(const void *rom) {
    memset(ram,0,sizeof ram); memcpy(ram,rom,16384);
    memset(csr,0,sizeof csr); memset(r,0,sizeof r);
    memset(slot,0,sizeof slot); memset(faults,0,sizeof faults);
    for(U i=0;i<5;i++){ U p=i==4?31:i; slot[i]=V|(p<<6)|(p<<1); }
    for(int i=5;i<9;i++) age[i]=4;
    pc=cmd=delay=timer=clocking=steps=ticks=changes=lastid=err=pending=evicted=0;
    min_sp=16384; last_io=~0u; kernel=1;
}
API U stat_chip(U n) {
    switch(n) {
        case 32:return pc; case 33:return tx; case 34:return err; case 35:return steps;
        case 36:return ticks; case 37:return changes; case 38:return min_sp;
        case 39:return csr[0x342]; case 40:return csr[0x341]; case 41:return csr[0x343];
        case 42:return STATUS;
    }
    if(n<32)return faults[n];
    if(n>=50 && n<82)return trace[(steps+n-50)&31];
    return 0;
}
API int inject(U c,U v) {
    U e;
    if((STATUS & 0x3be)!=0) return 0;
    switch(c){
        case 0x21:case 0x22:case 0x24: csr[0x7c4]=c&15; e=8; break;
        case 0x38:e=2;break; case 0x30:e=4;break;
        case 8:e=16;break;case 0:e=32;break;
        case 0x4a:e=128;break;case 0x48:e=256;break;case 0x40:e=512;break;
        default:e=2048;
    }
    rx=v; STATUS|=e;
    return 1;
}
static void trap(U n,U v) {
    if(n<32) faults[n]++;
    csr[0x341]=pc; csr[0x342]=n; csr[0x343]=v;
    csr[0x300]=(kernel?0x1800:0)|((csr[0x300]&8)<<4);
    kernel=1; pc=csr[0x305];
}
static int translate(U va,U wr,U fetch) {
    U tag=((kernel?0:csr[0x7c3])<<26)|((va>>12)<<6);
    int b=-1;
    for(int i=0;i<9;i++) {
        if(age[i]==4 || (slot[i]&0x7fffffc0u)!=tag)continue;
        if(b<0 || ((slot[i]&V)>(slot[b]&V)) ||
           (((slot[i]^slot[b])&V)==0 && age[i]<age[b])) b=i;
    }
    if(b<0){trap(fetch?24:26,va);return -1;}
    if(!(slot[b]&V)){trap(fetch?25:27,va);return -1;}
    if(wr && (slot[b]&1)){trap(28,va);return -1;}
    if(!kernel && b>=5){
        for(int i=5;i<9;i++) if(age[i]<age[b])age[i]++;
        age[b]=0;
    }
    return (int)(((slot[b]>>1)&31)*4096+(va&4095));
}
static void io(U op,U x) {
    if(op<3){
        clocking=(op==0);
        if(op==2){timer=0;STATUS&=~1u;}
    } else if(op>=0x100 && op<=0x105) {
        static const U typ[]={0x3a,0x38,0x30,0x4a,0x48,0x40};
        if(delay) err=5;
        tx=(op==0x102||op==0x105)?0:x;
        pending=1;cmd=typ[op-0x100];delay=140;
    } else if(op==0x205) {
        int j=5;
        for(int i=6;i<9;i++) if(age[i]>age[j])j=i;
        if(age[j]!=4 && (slot[j]&V)){evicted=slot[j];STATUS|=1024;}
        for(int i=5;i<9;i++) if(age[i]<3)age[i]++;
        slot[j]=x;age[j]=0;
    } else if(op>=0x201 && op<=0x204) {
        for(int i=5;i<9;i++) if(age[i]!=4 && !((slot[i]^x)&0x7fffffc0u)){
            if(op<=0x202) slot[i]=(slot[i]&0x7fffffc1u)|(x&62)|(op==0x201?V:0);
            else slot[i]=(slot[i]&~1u)|(op==0x203);
        }
    } else err=6;
}
static U sx(U v,int bits) { return (U)((S)(v<<(32-bits))>>(32-bits)); }
API int execute(U count) {
    while(count-- && !err) {
        if(delay && --delay==0) STATUS|=64;
        if(clocking && ++timer>=10000){ STATUS|=1;clocking=0; }
        trace[steps++&31]=pc;
        if(!kernel && (STATUS&MASK)){
            if(STATUS&MASK&1)ticks++;
            trap((STATUS&MASK&1)?0x80000007:0x8000000b,0); continue;
        }
        if(kernel && r[2] && r[2]<min_sp)min_sp=r[2];
        int f=translate(pc,0,1); if(f<0)continue;
        U w; memcpy(&w,ram+f,4);
        U rd=(w>>7)&31, a=r[(w>>15)&31], b=r[(w>>20)&31], fn=(w>>12)&7;
        U op=w&127, next=pc+4, val=0, imm=sx(w>>20,12);
        switch(op) {
        case 0x37:val=w&~4095u;break;
        case 0x17:val=pc+(w&~4095u);break;
        case 0x6f:
            val=next;
            next=pc+sx(((w>>31)<<20)|(w&0xff000)|((w>>9)&0x800)|((w>>20)&0x7fe),21);
            break;
        case 0x67:val=next;next=(a+imm)&~1u;break;
        case 0x63: {
            rd=0;
            U cond=fn<4?(a==b):fn<6?((S)a<(S)b):(a<b);
            if(cond^(fn&1)) next=pc+sx(((w>>31)<<12)|((w<<4)&0x800)|((w>>20)&0x7e0)|((w>>7)&30),13);
            break;
        }
        case 0x13:case 0x33:
            if(op==0x13)b=imm;
            switch(fn) {
                case 0:val=(op==0x33 && (w&(1u<<30)))?a-b:a+b;break;
                case 1:val=a<<(b&31);break; case 2:val=(S)a<(S)b;break;
                case 3:val=a<b;break;case 4:val=a^b;break;
                case 5:val=(w&(1u<<30))?(U)((S)a>>(b&31)):a>>(b&31);break;
                case 6:val=a|b;break;case 7:val=a&b;break;
            }
            break;
        case 3:case 0x23: {
            U st=op==0x23;
            U va=a+(st?sx(((w>>20)&0xfe0)|rd,12):imm);
            int p=translate(va,st,0); if(p<0)continue;
            U bytes=1u<<(fn&3);
            if(bytes>4 || (va&(bytes-1))){err=2;break;}
            if(st)rd=0;
            if(p>=0x1f000){
                if(!kernel||bytes!=4||last_io+1==steps){err=4;break;}
                last_io=steps;
                U ix=(p&4095)>>2;
                if(st)io(ix,b); else val=ix==0x200?evicted:rx;
            } else if(st) memcpy(ram+p,&b,bytes);
            else {memcpy(&val,ram+p,bytes); if(fn<2)val=sx(val,8*bytes);}
            break;
        }
        case 0x73:
            if(w==0x73){trap(kernel?11:8,0);continue;}
            if(!kernel){ trap(2,w);continue; }
            if(w==0x30200073){
                kernel=(csr[0x300]>>11)==3;
                next=csr[0x341];
                if(!kernel && lastid!=csr[0x7c3]){lastid=csr[0x7c3];changes++;}
            } else if(fn==1 || fn==2){
                U n=w>>20; val=csr[n];
                if(n==0x7c0)csr[n]&=~(a&0xffe);
                else csr[n]=fn==1?a:(a|val);
            } else err=3;
            break;
        default:trap(2,w);continue;
        }
        if(rd)r[rd]=val;
        pc=next;
        if(pending){pending=0;return (int)cmd;}
    }
    return err?-2:-1;
}
