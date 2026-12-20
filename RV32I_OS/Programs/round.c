#include "os.h"
int main(void) {
    for(int round=0;round<5;round++) {
        for(volatile unsigned i=0;i<3500;i++) {}
        puts("Tick");
    }
    return 0;
}
