#include "os.h"
int main(void) {
    volatile unsigned *p=persistent_alloc(1,4096);
    if(!p) return 2;
    if(*p==0x52673521) { puts("persist OK"); return 0; }
    if(*p) return 3;
    *p=0x52673521;
    persistent_sync();
    puts("saved");
    return 0;
}
