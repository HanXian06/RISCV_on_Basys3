#include "os.h"

// World-space traffic. The same six-lane pattern repeats every six vans.
// Position of van n = origin + n * spacing. Cars never affect this stream.
static void hex(char *p,unsigned v,int n){
    while(n){p[--n]="0123456789abcdef"[v&15]; v>>=4;}
}
int main(void){
    if(getpid()!=5) return 2;
    char line[16],out[23]="0400000000000000000000";
    int last=0;
    unsigned origin=7200;
    for(;;){
        if(readline(line,sizeof line)!=15 || line[0]==last) continue;
        last=line[0]; out[0]=line[1]; out[2]=last;
        if(line[1]=='R') origin=7200;
        if(line[1]=='D') origin+=90;
        hex(out+3,origin,8);
        hex(out+11,23040,4);
        hex(out+15,90,2);
        hex(out+17,1|(4<<3)|(2<<6)|(0<<9)|(5<<12)|(3<<15),5);
        out[line[1]=='B'?11:22]=0;
        puts(out);
    }
}
