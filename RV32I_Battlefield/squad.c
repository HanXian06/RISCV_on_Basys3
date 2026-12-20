#include "os.h"

// Six ASIDs, each owning one 8-person squad. Input is an immutable
// snapshot: seq, time, five objective owners, player order, 48 XY pairs.
// Every field is printable ASCII. A missing X denotes a downed character.
static unsigned step(unsigned *r){
    *r ^= *r<<13; *r ^= *r>>17; *r ^= *r<<5;
    return *r;
}
static int mag(int n){return n<0?-n:n;}
int main(void){
    int group=getpid()-1;
    if((unsigned)group>=6)return 1;
    int side=group>=3,home=side?4:0,other=4-home;
    int lane=1+group%3, last=0;
    unsigned seed=125+group;
    char in[112],out[28];
    out[1]='0'+group;
    out[26]=0;
    for(;;){
        if(readline(in,sizeof in)!=104 || last==in[0])continue;
        last=in[0]; out[0]=last;
        int order=in[7]-33,team=34+side;
        int phase=(in[1]-33)/12;
        for(int j=0;j<8;j++){
            int id=group*8+j, x=in[8+2*id]-33,y=in[9+2*id]-33;
            unsigned r=step(&seed);
            int goal=lane;
            if(in[2+home]!=team && j<3) goal=home;
            else if(group==0 && order<5) goal=order;
            else if(in[2+lane]==team && j>=2){
                int flank=1+((lane+phase+j)%3);
                goal=in[2+flank]!=team?flank:other;
            }
            int nearest=48,best=19;
            if(x)for(int k=side?0:24;k<(side?24:48);k++){
                int tx=in[8+k*2]-33;
                if(!tx)continue;
                int dx=mag(tx-x),dy=mag(in[9+k*2]-33-y);
                int range=dx+dy-((dx<dy?dx:dy)>>1);
                if(range<best){ best=range;nearest=k; }
            }
            // Output: objective + respawn base, opponent, motion and action bits.
            int spawn=in[2+lane]==team?lane:in[2+home]==team?home:5;
            int mode=0;
            if(nearest!=48){
                if(best<10)mode=1+(r&1);
                if(best<3)mode=3;
                if((r>>8&31)<(unsigned)(21-best))mode|=4;
            }
            out[2+3*j]=33+goal+spawn*6;
            out[3+3*j]=33+nearest;
            out[4+3*j]=33+mode;
        }
        puts(out);
    }
}
