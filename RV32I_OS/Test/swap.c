#include "os.h"
int main(void) {
    volatile unsigned *p=malloc(30*4096);
    if(!p) return 3;
    for(unsigned i=0;i<30;i++) p[1024*i]=i+91;
    for(unsigned i=0;i<30;i++) if(p[1024*i]!=i+91) return 4;
    free((void*)p);
    puts("swap OK");
    return 0;
}
