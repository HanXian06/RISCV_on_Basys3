#pragma once
// 简化接口。a7 是服务号，a0、a1 传参，a0 接收返回值。
static inline int os_call(int no, unsigned a, unsigned b) {
    register unsigned x asm("a0")=a, y asm("a1")=b, n asm("a7")=no;
    asm volatile("ecall":"+r"(x):"r"(y),"r"(n):"memory");
    return (int)x;
}
static inline void exit(int rc) { os_call(0,rc,0); for(;;) {} }
static inline int putchar(int c) { return os_call(1,c,0); }
static inline int puts(const char *s) { return os_call(2,(unsigned)s,0); }
static inline int getchar(void) { return os_call(3,0,0); }
static inline int readline(char *buf,unsigned cap) { return os_call(4,(unsigned)buf,cap); }
static inline void *malloc(unsigned size) { return (void*)os_call(5,size,0); }
static inline int free(void *p) { return os_call(6,(unsigned)p,0); }
static inline void yield(void) { os_call(7,0,0); }
static inline void *persistent_alloc(unsigned id,unsigned size) {
    return (void*)os_call(8,id,size);
}
static inline int persistent_sync(void) { return os_call(9,0,0); }
static inline int getpid(void) { return os_call(10,0,0); }
