#include "os.h"
volatile unsigned counter=14;
volatile unsigned blank;
int main(void) {
    if(counter!=14 || blank) return 8;
    counter++; blank=99;
    puts("globals OK");
    return 0;
}
