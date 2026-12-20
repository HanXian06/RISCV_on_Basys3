#include "os.h"
int main(void) {
    // 写用户代码页，硬件应报告只读异常。
    asm volatile("sw zero,4(zero)" ::: "memory");
    return 99;
}
