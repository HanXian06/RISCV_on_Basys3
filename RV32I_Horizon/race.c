#include "os.h"

// One car per ASID. Distances are in 1/72 m, one tick = 50 ms.
typedef struct { int x, speed, distance, energy, hit, boost, target, lateral, crash, shield, turbo; } Car;
static int abs_i(int v) { return v < 0 ? -v : v; }
static int clamp(int v,int a,int b) { return v<a?a:v>b?b:v; }
static Car grid(int id) { int x=(int[]){-15,-5,5,15}[id]; return (Car){.x=x,.target=x,.energy=100}; }

static int curve(int section){
    int n="0011221100334433"[section&15]-'0';
    return n>2 ? 2-n : n;
}

static void drive(Car *c,int id,int keys,int busy,int obstacle,int events){
    int wet=events&2;
    if(events&4){ c->turbo=40; c->energy=100; }
    if(events&8) c->shield=1;
    if(c->crash){ c->crash--; c->boost=0; c->hit=0; return; }
    int section = (c->distance >> 12) & 15;
    int bend=curve(section);
    int steer = !!(keys&2)-!!(keys&1);
    int throttle=keys&4, brake=keys&8, nitro=keys&16;
    // Six lane centres from -25 to 25. Commit to one lane before choosing again.
    int lane=(c->target+25)/10;
    int blocked=busy & (1<<lane);
    int phase=(c->distance>>13)&3;
    int ai=id || (keys&32);
    if(ai){
        int preferred;
        if(id==0) preferred=bend>0?4:bend<0?1:2;
        else if(id==1) preferred=phase&1?1:4;
        else if(id==2) preferred=bend>0?5:0;
        else preferred=phase&1?3:5;
        int direction=clamp(preferred-lane,-1,1);
        if(blocked && !direction) direction=lane<3?1:-1;
        if(abs_i(c->x-c->target)<=1 && c->speed>75){
            for(int try=0;try<2 && direction;try++,direction=-direction){
                int next=lane+direction;
                if(next>=0 && next<6 && !(busy & (1<<next))){
                    c->target+=10*direction;
                    break;
                }
                if(!blocked) break;
            }
        }
        throttle=1;
        brake=blocked && obstacle && abs_i(c->x-(obstacle-33))<8;
        nitro=id==0?!bend:id==1?((phase==0||phase==2) && c->distance>1200):id==2?abs_i(bend)==2:phase==3;
        if(c->energy<12 && !c->boost) nitro=0;

    }
    if(c->hit) c->hit--;
    c->boost=(c->turbo || (nitro && c->energy>=3)) && !brake;
    if(c->turbo) c->turbo--;
    c->energy=clamp(c->energy+(c->boost?-3:1),0,100);
    int limit=214-abs_i(bend)*10;
    if(id==0) limit+=ai?0:12;
    if(id==1) limit+=phase==0?24:-11;
    if(id==2) limit+=abs_i(bend)*15-12;
    if(id==3) limit+=phase==3?48:-6;
    if(wet) limit-=22;
    if(c->boost) limit+=62;
    c->speed=clamp(c->speed+(brake?-13:!throttle?-4:c->speed>limit?-5:c->boost?10:5),0,limit+55);
    // Accumulate fractional lateral motion. Positive bends turn right.
    // At 200 km/h a sharp turn pushes a coasting car about one lane per second.
    int push=bend*c->speed*c->speed;
    int turn=steer*clamp(c->speed*1600,0,196608);
    if(ai){
        int error=c->target-c->x;
        turn=clamp(error*78000+push/2,-196608,196608);
    }
    if(wet){ turn-=turn/5; push+=push/4; }
    if(c->speed){
        c->lateral+=turn-push;
        while(c->lateral>=131072){ c->x++; c->lateral-=131072; }
        while(c->lateral<=-131072){ c->x--; c->lateral+=131072; }
    }
    if(abs_i(c->x)>26){
        c->x=clamp(c->x,-26,26); c->lateral=0;
        if(!c->hit){ c->speed-=c->speed>>2; c->hit=5; }
    }
    if(!ai) c->target=clamp((c->x+30)/10,0,5)*10-25;
    // A van impact stalls the drivetrain for a full second, including this step.
    if(events&1){
        if(c->shield) c->shield=0;
        else{
            c->speed=c->energy=c->boost=c->turbo=c->lateral=0;
            c->crash=19; c->hit=0;
            return;
        }
    }else if(obstacle && abs_i(c->x-(obstacle-33))<8 && !c->hit){
        c->speed-=c->speed>>2;
        c->hit=8;
    }
    c->distance+=c->speed;
}

static void hex(char *dst,unsigned v,int digits){
    while(digits){dst[--digits]="0123456789abcdef"[v&15]; v>>=4;}
}
int main(void){
    int id=getpid()-1;
    if((unsigned)id>=4) return 2;
    Car c=grid(id);
    char line[16],out[27];
    int last=0;
    for(;;){
        // ASK carries no PID. Duplicate broadcasts never advance a car twice.
        if(readline(line,sizeof line)!=15 || line[0]==last) continue;
        last=line[0];
        out[0]=line[1]; out[1]='0'+id; out[2]=last;
        if(line[1]=='B'){
            Car b=grid(id);
            unsigned hash=1;
            for(unsigned i=0;i<32768;i++){
                drive(&b,id,36,(i>>7)&63,(i&127)==0?33:0,0);
                hash=(hash<<5)^(hash>>27)^(unsigned)b.distance^(unsigned)b.x;
            }
            hex(out+3,hash,8); out[11]=0;
        }else{
            if(line[1]=='R') c=grid(id);
            else {
                int events=(line[12]-33)*2;
                if((line[11]-33)&(1<<id)) events|=1;
                if((line[13]-33)&(1<<id)) events|=4;
                if((line[14]-33)&(1<<id)) events|=8;
                drive(&c,id,line[2]-33,line[3+id]-33,line[7+id]-33,events);
            }
            hex(out+3,c.distance,8); hex(out+11,c.x+32,2);
            hex(out+13,c.speed,3); hex(out+16,c.energy,2);
            hex(out+18,c.hit+16*c.boost,2); hex(out+20,c.target+32,2); int segment=c.distance>>12;
            hex(out+22,curve(segment)+2,1); hex(out+23,curve(segment+1)+2,1); hex(out+24,c.crash+32*c.shield+64*(c.turbo>0),2); out[26]=0;
        }
        puts(out);
    }
}
