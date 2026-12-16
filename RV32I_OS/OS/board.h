#pragma once
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;
typedef signed int i32;
#define PAGE 4096u
#define MASK (PAGE-1)
#define MMIO 0x1f000u
#define MEM_SIZE (64u<<20)
#define CSR_R(n) ({u32 v__; __asm__ volatile("csrrs %0, " #n ", x0":"=r"(v__)::"memory");v__;})
#define CSR_W(n,v) __asm__ volatile("csrrw x0, " #n ", %0"::"r"((u32)(v)):"memory")
// MMIO.addr 是操作编号。LW/SW 访问的字节偏移是编号的四倍。
// 插入一个普通指令，让 mmio.req_taken 有一拍复位。
static inline void out(u32 op, u32 v) {
    *(volatile u32 *)(MMIO+4*op)=v;
    __asm__ volatile("nop" ::: "memory");
}
static inline u32 rxword(void) {
    u32 value=*(volatile u32 *)(MMIO+4*0x101);
    __asm__ volatile("nop" ::: "memory");
    return value;
}
enum { RUN_TIMER=0, STOP_TIMER, CLEAR_TIMER,
       CTRL=0x100, TEXT, TEXT_END, ADDR, DATA, END,
       VALID0=0x202, RO1, RO0, FILL };
enum { TICK=1, IN_WORD=2, IN_DONE=4, CMD=8, PROG_WORD=16, PROG_DONE=32,
       SENT=64, MEM_ADDR=128, MEM_WORD=256, MEM_DONE=512, REPLACED=1024, FRAME_ERR=2048 };
enum { ASK=1, BOOTED=2, BYE=3, ACCEPT=4, INSTALLED=5, ERROR=6, STARTED=7, EXITED=8, PANIC=9,
       DELETED=12, DATA_CLEARED=13 }; // 10、11 用于串口重传
#define V 0x80000000u
#define RO 1u
#define DIRTY 0x4000u
#define KEEP 0x8000u
#define DISK 0x3fffu
#define PROCS 8
#define PAGES 128
#define STACK_LOW 0x7fff0000u
#define STACK_TOP 0x80000000u
#define HEAP 0x100000u
#define PERSIST 0x40000000u
#define NAMES 16
#define METAPAGE 4
#define FIRST 5
#define LAST 30
#define WORDS 1024
#define LINE 128
// 原始帧的低 32 位为 TLB 所需位，另一个字的低 16 位是磁盘页号、dirty、persistent。
typedef struct { u32 map, backing; } Page;
typedef struct { u32 x[32]; u32 pc; } Context;
typedef struct {
    Context c;
    u32 address, aux;
    u8 asid, program, state, rc;
} Proc;
typedef struct { u16 value[64]; } Entry;
typedef struct { u32 bitmap[512]; Entry programs[NAMES]; } Directory;
_Static_assert(sizeof(Directory)==PAGE,"catalog size");
_Static_assert(sizeof(Proc)==144,"trap layout");
enum { FREE, READY, FAULT, SEND, PRINT, REQUEST, INPUT, COPY, SYNC, CLOSING, SYSCALL };
extern void enter_user(Context *) __attribute__((noreturn));
extern void fatal(void) __attribute__((noreturn));
