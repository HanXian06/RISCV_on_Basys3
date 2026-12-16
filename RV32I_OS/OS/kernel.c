#include "board.h"

// 内核只在用户态被打断。内核空闲时直接轮询 CSR，等待串口和定时器事件。
static Proc procs[PROCS], *current, *reader, *writer, *sent_proc;
static Page pages[PAGES];
static u8 extent[PAGES];              // malloc 的首页记录连续页数
static u8 next_id, cached;
static u8 fifo[LAST-FIRST+1], fifo_count;
static void forget_frame(u32 n) {
    for(u32 i=0;i<fifo_count;i++) if(fifo[i]==n) {
        --fifo_count;
        for(;i<fifo_count;i++) fifo[i]=fifo[i+1];
        return;
    }
}
static u8 cmd, shutting, tx_busy, input_len, meta_dirty, edit_id, edit_result;
static u32 arg, notice;
static u8 line[LINE];

enum { IDLE, BOOT, FETCH, STORE, PROGRAM, META };
static struct {
    int kind, index;
    u32 address, received;
    u32 frame;
    Page *target;
} bus;
static struct {
    u8 id, count, index, frame, accepting;
    u32 words;
} load;

static inline void timer_reset(void) { out(CLEAR_TIMER,0); }
// 正常流量无需逐帧确认。只有 SUM8 失败时用已有控制帧要求回放。
// 序号是复位后各方向正常帧的累计数，线上只占 24 位。
#define SEQMASK 0xffffffu
#define RETRY 10u
#define ALIGN_STREAM 11u
static u32 rxseq,txseq,history[256],replay;
static u8 operations[256],lost,align_pending,replaying;
static void emit(u32 op,u32 word) { tx_busy=1; out(op,word); }
static void send(u32 op,u32 word) {
    operations[txseq&255]=op-CTRL;
    history[txseq&255]=word;
    txseq=(txseq+1)&SEQMASK;
    emit(op,word);
}
static int recovery_tx(void) {
    if(lost==1) {
        emit(CTRL,(rxseq<<8)|RETRY); lost=2;
    } else if(align_pending) {
        emit(CTRL,(replay<<8)|ALIGN_STREAM); align_pending=0;
    } else if(replaying && replay!=txseq) {
        emit(CTRL+operations[replay&255],history[replay&255]);
        replay=(replay+1)&SEQMASK;
        if(replay==txseq) replaying=0;
    } else return 0;
    return 1;
}
static void report(u32 code,u32 info) { notice=code|(info<<8); }
static void tlb(u32 map) { out(FILL,map); cached=0; }

// 内核态 ASID 固定为 0。用动态槽临时访问物理页，内核页 0..3 和 MMIO 由硬件固定。
// 每次填 TLB 后重新确认临时映射。调用者不能跨越其他映射操作长期持有这个指针。
static void *frame(u32 n) {
    if(cached!=n) {
        tlb(V|(n<<6)|(n<<1));
        cached=n;
    }
    return (void *)(n<<12);
}
static Directory *directory(void) { return frame(METAPAGE); }
static Entry *record(u32 id) { return &directory()->programs[id-1]; }
static void zero(void *ptr,u32 bytes) {
    u32 *p=ptr;
    while(bytes) { *p++=0; bytes-=4; }
}
static void bit(u32 n,int used) {
    u32 *word=&directory()->bitmap[n>>5], mask=1u<<(n&31);
    if(used) *word |= mask;
    else *word &= ~mask;
}
static u32 disk_alloc(void) {
    Directory *d=directory();
    for(u32 i=0;i<512;i++) {
        u32 free_bits=~d->bitmap[i];
        if(free_bits) {
            u32 off=0;
            while(!(free_bits&1)) { free_bits>>=1; off++; }
            u32 result=(i<<5)+off;
            bit(result,1);
            return result;
        }
    }
    return 0;
}
// 目录只包含程序和持久页。开机重建位图，自动回收上一次运行的换出位置。
static void mount(void) {
    Directory *d=directory();
    zero(d->bitmap,sizeof d->bitmap);
    for(u32 i=0;i<=METAPAGE;i++) bit(i,1);
    for(u32 i=0;i<NAMES;i++) {
        u16 *v=d->programs[i].value;
        for(u32 j=1;j<64;j++) if(v[j]) {
            if(v[j]<=METAPAGE || v[j]>DISK ||
               (d->bitmap[v[j]>>5]&(1u<<(v[j]&31)))) fatal();
            bit(v[j],1);
        }
    }
    report(BOOTED,0);
}
static void begin(int kind,u32 disk,u32 f,Page *target) {
    bus.kind=kind;
    bus.frame=f;
    bus.target=target;
    bus.address=disk<<12;
    bus.received=0;
    bus.index=-1;
    if(kind!=FETCH && kind!=BOOT) bus.address|=V; // 地址位 31 区分写和读
}
static void halt(void) __attribute__((noreturn));
static void halt(void) {
    timer_reset();
    CSR_W(0x7c2,0);
    for(;;) __asm__ volatile("nop");
}
void fatal(void) {
    out(CTRL,PANIC | (CSR_R(0x342)<<8));
    halt();
}
static void flush_meta(void) {
    meta_dirty=0;
    begin(META,METAPAGE,METAPAGE,0);
}
static void accepted(void) {
    load.words=0;
    load.accepting=1;
    report(ACCEPT,load.index);
}
static void finish_bus(void) {
    int kind=bus.kind;
    bus.kind=IDLE;
    if(kind==BOOT) mount();
    if(kind==FETCH) bus.target->map|=V;
    if(kind==STORE) bus.target->backing &= ~DIRTY;
    if(kind==PROGRAM) {
        if(++load.index<load.count) accepted();
        else flush_meta();
    } else if(kind==META && load.id) {
        forget_frame(load.frame);
        report(INSTALLED,load.id);
        load.id=0;
    } else if(kind==META && edit_id) {
        report(edit_result,edit_id);
        edit_id=0;
    }
}
// 每次只交一帧给 Controller。发送完成由 EVENT_STATUS[6] 报告。
static void advance_bus(void) {
    if(bus.index<0) {
        send(ADDR,bus.address);
        bus.index=(bus.address&V)?0:WORDS;
    } else if(bus.index<WORDS) {
        u32 *p=frame(bus.frame);
        send(DATA,p[bus.index++]);
    } else if(bus.index==WORDS) {
        send(END,0); bus.index++;
    } else if(bus.address&V) finish_bus();
}
static void memory_rx(u32 flags,u32 word) {
    if(bus.kind!=BOOT && bus.kind!=FETCH) fatal();
    if(flags&MEM_ADDR) {
        if(word!=bus.address) fatal();
        bus.received=1;
    }
    if(flags&MEM_WORD) {
        if(!bus.received || bus.received>WORDS) fatal();
        u32 *p=frame(bus.frame);
        p[bus.received++-1]=word;
    }
    if(flags&MEM_DONE) {
        if(bus.received!=WORDS+1) fatal();
        finish_bus();
    }
}

static u32 key(Proc *p,u32 va) {
    return ((u32)p->asid<<26)|((va>>12)<<6);
}
static u32 ppn(Page *e) { return (e->map>>1)&31; }
static u32 vpn(Page *e) { return (e->map>>6)&0xfffff; }
static int belongs(Page *e,Proc *p) {
    return ((e->map>>26)&31)==p->asid;
}
static Page *lookup(Proc *p,u32 va) {
    u32 tag=key(p,va);
    for(Page *e=pages;e<pages+PAGES;e++)
        if((e->map&0x7fffffc0u)==tag) return e;
    return 0;
}
static Page *reserve(Proc *p,u32 va,u32 backing,u32 ro) {
    for(Page *e=pages;e<pages+PAGES;e++) if(!e->map) {
        e->map=key(p,va)|ro;
        e->backing=backing;
        return e;
    }
    return 0;
}
static Proc *owner(Page *e);
static void drop(Page *e) {
    out(VALID0,e->map);
    if(e->map&V) forget_frame(ppn(e));
    u32 n=e->backing&DISK;
    if(n && !(e->backing&KEEP) &&
       (vpn(e)>=31 || n!=record(owner(e)->program)->value[vpn(e)+1])) bit(n,0);
    e->map=e->backing=0;
    extent[e-pages]=0;
}
static Proc *owner(Page *e) {
    for(Proc *p=procs;p<procs+PROCS;p++)
        if(p->state && belongs(e,p)) return p;
    fatal();
}
// 只给临时数据分配独立的交换页，永远不覆盖安装时的数据模板。
static void save(Page *e) {
    u32 n=e->backing&DISK;
    if(vpn(e)<31 && n==record(owner(e)->program)->value[vpn(e)+1]) {
        // 初始可写数据的模板属于程序，不能被进程换出时的内容覆盖。
        n=0;
        e->backing&=~DISK;
    }
    if(!n) {
        n=disk_alloc();
        if(!n) fatal();
        e->backing|=n;
        if(e->backing&KEEP) {
            record(owner(e)->program)->value[32+vpn(e)-(PERSIST>>12)]=n;
            meta_dirty=1;
        }
    }
    out(VALID0,e->map);
    begin(STORE,n,ppn(e),e);
}
// 队列按物理页首次占用顺序排列。释放中间的页也不会改变其余页的先后关系。
static u32 obtain(void) {
    u32 n=FIRST;
    if(fifo_count==sizeof fifo) {
        n=fifo[0];
        Page *e=pages;
        for(;e<pages+PAGES;e++) if((e->map&V) && ppn(e)==n) break;
        if(e==pages+PAGES) fatal();
        if(e->backing&DIRTY) { save(e); return 0; }
        out(VALID0,e->map);
        e->map &= ~V;
        forget_frame(n);
    } else {
        u32 mask=0;
        for(u32 i=0;i<fifo_count;i++) mask|=1u<<fifo[i];
        while(mask&(1u<<n)) n++;
    }
    fifo[fifo_count++]=n;
    return n;
}
static void close_proc(Proc *p,u32 rc) {
    if(reader==p) reader=0;
    if(writer==p) writer=0;
    p->rc=rc;
    p->state=CLOSING;
}
// 入口先放 valid=0 的映射。只有真正取指或访存才占用一个物理页。
static Page *ensure(Proc *p,u32 va,int write) {
    Page *e=lookup(p,va);
    u32 v=va>>12;
    if(!e) {
        if(v<31) {
            u16 *r=record(p->program)->value;
            if(r[v+1]) e=reserve(p,va,r[v+1],v<r[0]);
        } else if(va>=STACK_LOW && va<STACK_TOP) e=reserve(p,va,0,0);
    }
    if(!e || (write && (e->map&RO))) {
        close_proc(p,write?28:26);
        return 0;
    }
    if(!(e->map&V)) {
        u32 n=obtain();
        if(!n) return 0;
        e->map=(e->map&~62u)|(n<<1);
        u32 d=e->backing&DISK;
        if(d) { begin(FETCH,d,n,e); return 0; }
        zero(frame(n),PAGE);
        e->map|=V;
    }
    if(write) e->backing|=DIRTY;
    return e;
}
static void resolve(Proc *p) {
    Page *e=ensure(p,p->address,p->aux==28);
    if(!e) return;
    // 全部同名槽先作废，再插入有效条目。软件表中的 RO 是实际权限。
    // 未修改的可写页暂时只读，第一次写入得到 cause=28。
    out(VALID0,e->map);
    tlb(e->map | ((e->backing&DIRTY)?0:RO));
    p->state=READY;
}
static void release(Proc *p,u32 va,u32 count) {
    while(count--) {
        Page *e=lookup(p,va);
        if(e) drop(e);
        va+=PAGE;
    }
}
static u32 allocate(Proc *p,u32 size,u32 id) {
    if(!size || size>PAGE*PAGES) return 0;
    u32 count=(size+MASK)>>12, base=HEAP;
    if(id) {
        if(id>8 || count>4) return 0;
        base=PERSIST+((id-1)<<14);
    } else {
        u32 run=0;
        for(u32 i=0;i<PAGES;i++) {
            if(lookup(p,HEAP+(i<<12))) run=0;
            else if(++run==count) { base=HEAP+((i+1-count)<<12); break; }
        }
        if(run<count) return 0;
    }
    u32 created=0;
    for(u32 i=0;i<count;i++) {
        u32 v=base+(i<<12);
        if(id && lookup(p,v)) continue;
        u32 back=id?(KEEP|record(p->program)->value[32+((v-PERSIST)>>12)]):0;
        Page *e=reserve(p,v,back,0);
        if(!e) { release(p,base+(i-created)*PAGE,created); return 0; }
        if(!id && !i) extent[e-pages]=count;
        created++;
    }
    return base;
}
// 0x22 从低到高依次是程序号、只读页数、总页数、操作。删除时两个页数必须为 0。
// PC 只送镜像。程序页在 64 MiB 文件中的实际位置完全由内核决定。
static void reject(void) { report(ERROR,arg&255); cmd=0; }
static void command(void) {
    u32 id=arg&255;
    if(cmd==4) { shutting=1; cmd=0; return; }
    if(!id || id>NAMES) { reject(); return; }
    Entry *r=record(id);
    if(cmd==2 && (arg>>24)) {
        u32 op=arg>>24;
        if(op>2 || (arg&0xffff00u) || !r->value[0]) { reject(); return; }
        // 等输入、等待写回和正在退出的进程仍可能访问这些页。
        for(Proc *p=procs;p<procs+PROCS;p++)
            if(p->state!=FREE && p->program==id) { reject(); return; }
        // value[0] 是页数。1..31 存镜像页号，32..63 存持久页号。
        for(u32 j=(op==1?1:32);j<64;j++) {
            if(r->value[j]) bit(r->value[j],0);
            r->value[j]=0;
        }
        if(op==1) r->value[0]=0;
        edit_id=id;
        edit_result=op==1?DELETED:DATA_CLEARED;
        flush_meta();
    } else if(cmd==2) {
        u32 ro=(arg>>8)&255, count=(arg>>16)&255;
        if(!ro || ro>count || count>31 || r->value[0]) { reject(); return; }
        u32 n=obtain();
        if(!n) return;
        r=record(id);
        load.id=id; load.count=count; load.index=0; load.frame=n;
        r->value[0]=ro;
        for(u32 j=1;j<=count;j++) r->value[j]=disk_alloc();
        accepted();
    } else if(cmd==1) {
        if(!r->value[0] || !r->value[1]) { reject(); return; }
        Proc *p=0;
        for(Proc *q=procs;q<procs+PROCS;q++) {
            if(!q->state) p=q;
            else if(q->program==id) { reject(); return; }
        }
        if(!p) { reject(); return; }
        // 进程槽位最多 8 个。ASID 按 1..31 轮转，跳过仍在用的编号。
        int used;
        do {
            if(++next_id==32) next_id=1;
            used=0;
            for(Proc *q=procs;q<procs+PROCS;q++)
                if(q->state && q->asid==next_id) used=1;
        } while(used);
        zero(p,sizeof *p);
        p->program=id; p->asid=next_id;
        p->c.x[2]=STACK_TOP;
        Page *e=reserve(p,0,r->value[1],RO);
        if(!e) { reject(); return; }
        tlb(e->map);
        p->state=READY;
        report(STARTED,(id<<8)|p->asid);
    }
    cmd=0;
}
static void program_rx(u32 status,u32 word) {
    if(!load.accepting) fatal();
    if(status&PROG_WORD) {
        if(load.words>=WORDS) fatal();
        u32 *dst=frame(load.frame);
        dst[load.words++]=word;
    }
    if(status&PROG_DONE) {
        if(load.words!=WORDS) fatal();
        load.accepting=0;
        begin(PROGRAM,record(load.id)->value[load.index+1],load.frame,0);
    }
}

static void result(Proc *p,u32 value) { p->c.x[10]=value; p->state=READY; }
static void syscall(Proc *p) {
    u32 a=p->c.x[10], b=p->c.x[11];
    p->address=a; p->aux=b;
    switch(p->c.x[17]) {
    case 0: close_proc(p,a); break;
    case 1: p->aux=1; p->state=PRINT; break;
    case 2: p->aux=0; p->state=PRINT; break;
    case 3: p->aux=0; p->state=REQUEST; break;
    case 4: if(!b) result(p,-1); else p->state=REQUEST; break;
    case 5: result(p,allocate(p,a,0)); break;
    case 6: {
        Page *e=lookup(p,a);
        if(!e || (a&MASK) || !extent[e-pages]) result(p,-1);
        else { release(p,a,extent[e-pages]); result(p,0); }
        break;
    }
    case 7: result(p,0); break;
    case 8: result(p,a?allocate(p,b,a):0); break;
    case 9: p->state=SYNC; break;
    case 10: result(p,p->asid); break;
    default: result(p,-1);
    }
}
static void input_rx(u32 flags,u32 word) {
    if(!reader || reader->state!=INPUT) return;
    if(flags&IN_WORD) {
        for(int i=0;i<4;i++,word>>=8)
            if((word&255) && input_len<LINE-1) line[input_len++]=word;
    }
    if(flags&IN_DONE) {
        if(!reader->aux) {
            result(reader,input_len?(int)line[0]:-1);
            reader=0;
        } else {
            if(reader->aux<=input_len) input_len=reader->aux-1;
            line[input_len]=0;
            reader->state=COPY;
        }
    }
}
static void copy_input(Proc *p) {
    for(u32 i=0;i<=input_len;i++) {
        u32 va=p->address+i;
        Page *e=ensure(p,va,1);
        if(!e) return;
        ((u8 *)frame(ppn(e)))[va&MASK]=line[i];
    }
    result(p,input_len); reader=0;
}
// 每完成一帧再取下一个字。每个字最多跨两页。
static void print(Proc *p) {
    writer=p;
    if(p->state==SEND) {
        send(TEXT_END,0);
        sent_proc=p; writer=0;
        return;
    }
    u32 value=0;
    if(p->aux) { value=p->address&255; p->state=SEND; }
    else {
        for(u32 i=0;i<4;i++) {
            u32 va=p->address+i;
            Page *e=ensure(p,va,0);
            if(!e) return;
            u32 ch=((u8 *)frame(ppn(e)))[va&MASK];
            if(!ch) { p->state=SEND; ch='\n'; }
            value|=ch<<(i*8);
            if(p->state==SEND) break;
        }
        p->address+=4;
    }
    send(TEXT,value);
}
static void finish_proc(Proc *p) {
    for(Page *e=pages;e<pages+PAGES;e++) if(belongs(e,p)) {
        if((e->backing&(KEEP|DIRTY))==(KEEP|DIRTY)) { save(e); return; }
    }
    if(meta_dirty) { flush_meta(); return; }
    if(p->state==SYNC) { result(p,0); return; }
    for(Page *e=pages;e<pages+PAGES;e++) if(belongs(e,p)) drop(e);
    report(EXITED,((u32)p->rc<<16)|((u32)p->program<<8)|p->asid);
    p->state=FREE;
}
static void events(void) {
    u32 s=CSR_R(0x7c0);
    if(!s) return;
    u32 data=0;
    if(s&(CMD|IN_WORD|PROG_WORD|MEM_WORD|MEM_ADDR)) data=rxword();
    CSR_W(0x7c0,s);
    if(s&FRAME_ERR) lost=1;
    if(s&TICK) { timer_reset(); current=0; }
    if(s&SENT) {
        tx_busy=0;
        if(sent_proc) { result(sent_proc,0); sent_proc=0; }
    }
    if(!(s&(CMD|IN_WORD|IN_DONE|PROG_WORD|PROG_DONE|MEM_ADDR|MEM_WORD|MEM_DONE))) return;
    if((s&CMD) && CSR_R(0x7c4)==1) {
        if((data>>24)==0xfd) {
            replay=data&SEQMASK;
            if(((txseq-replay)&SEQMASK)>256) fatal();
            align_pending=1; replaying=replay!=txseq;
            return;
        }
        if((data>>24)==0xfe) {
            if((data&SEQMASK)==rxseq) lost=0;
            return;
        }
    }
    if(lost) return;
    rxseq=(rxseq+1)&SEQMASK;
    if(s&(MEM_ADDR|MEM_WORD|MEM_DONE)) memory_rx(s,data);
    if(s&(IN_WORD|IN_DONE)) input_rx(s,data);
    if(s&(PROG_WORD|PROG_DONE)) program_rx(s,data);
    if(s&CMD) { cmd=CSR_R(0x7c4); arg=data; }
}
static u32 worker, cursor;
static Proc *next(u32 *slot) {
    u32 i=*slot; *slot=(i+1)&(PROCS-1); return &procs[i];
}
// 独占一笔传输，但不独占 CPU。等待期间只运行就绪进程。
static int work(void) {
    if(tx_busy) return 0;
    if(recovery_tx()) return 1;
    if(bus.kind) {
        if(bus.index>WORDS && !(bus.address&V)) return 0;
        advance_bus(); return 1;
    }
    if(notice) { send(CTRL,notice); notice=0; return 1; }
    if(load.id) return 0;
    if(cmd && !shutting) { command(); return 1; }
    if(shutting) {
        for(Proc *p=procs;p<procs+PROCS;p++) if(p->state) {
            close_proc(p,p->rc); finish_proc(p); return 1;
        }
        if(meta_dirty) { flush_meta(); return 1; }
        send(CTRL,BYE);
        while(!(CSR_R(0x7c0)&SENT)) {}
        halt();
    }
    if(writer) { print(writer); return 1; }
    for(int i=0;i<PROCS;i++) {
        Proc *p=next(&worker);
        switch(p->state) {
        case SYSCALL: syscall(p); break;
        case FAULT: resolve(p); break;
        case PRINT: print(p); break;
        case REQUEST:
            if(reader) continue;
            reader=p; input_len=0; p->state=INPUT;
            send(CTRL,ASK); break;
        case COPY: copy_input(p); break;
        case SYNC: case CLOSING: finish_proc(p); break;
        default: continue;
        }
        return 1;
    }
    return 0;
}
static void schedule(void) __attribute__((noreturn));
static void schedule(void) {
    for(;;) {
        events();
        if(work()) continue;
        if(shutting) continue;
        if(!current) {
            for(int i=0;i<PROCS;i++) {
                Proc *p=next(&cursor);
                if(p->state==READY) { current=p; break; }
            }
            if(!current) continue;
            timer_reset(); out(RUN_TIMER,0);
        }
        CSR_W(0x7c3,current->asid);
        enter_user(&current->c);
    }
}
void dispatch(Proc *p) {
    u32 cause=CSR_R(0x342);
    if(!(cause&V)) {
        current=0;
        timer_reset();
        if(cause==8) {
            p->c.pc+=4;
            p->state=SYSCALL;
        } else if(cause>=24 && cause<=28) {
            p->address=CSR_R(0x343); p->aux=cause;
            p->state=FAULT;
        } else close_proc(p,cause);
    }
    schedule();
}
void boot(void) {
    timer_reset();
    CSR_W(0x7c0,0xffe);
    CSR_W(0x7c2,0xbff);  // TLB 换出只影响缓存，软件页表仍然保留
    begin(BOOT,METAPAGE,METAPAGE,0);
    schedule();
}
