#include "os.h"
int main(void) {
    char line[96];
    puts("Enter text. Other processes can run while I wait.");
    if(readline(line,sizeof line)<0) return 1;
    puts(line);
    return 0;
}
