#include "os.h"

// P6 schedules rain and a repeating course of per-car shield / turbo pickups.
// The location and type of a gate stay fixed even when players separate.
static void hex(char *p,unsigned v,int n){
    while(n){p[--n]="0123456789abcdef"[v&15]; v>>=4;}
}
int main(void){
    if(getpid()!=6) return 2;
    char line[16],out[23]="0500000000000000000000";
    int last=0;
    unsigned clock=0;
    for(;;){
        if(readline(line,sizeof line)!=15 || line[0]==last) continue;
        last=line[0]; out[0]=line[1]; out[2]=last;
        if(line[1]=='R') clock=0;
        if(line[1]=='D') clock=(clock+1)&511;
        // 8 seconds of rain per 25.6 second cycle, first shower at 8 seconds.
        hex(out+3,5400,8);
        hex(out+11,14400,4);
        hex(out+15,(clock>=160 && clock<320)?1:0,1);
        hex(out+16,2|(4<<3)|(1<<6)|(3<<9)|(0<<12)|(5<<15),5);
        hex(out+21,5,1); // gate types repeat every four pickups, set = turbo
        out[line[1]=='B'?11:22]=0;
        puts(out);
    }
}
