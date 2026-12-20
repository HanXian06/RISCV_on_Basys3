#include "rv32.h"

int main(void) {
    int n;
    puts("请输入一个整数，范围为 -46340 到 46340");
    if (!os_read_int(&n) || n < -46340 || n > 46340) {
        puts("输入无效");
        return 1;
    }
    os_printf("%d 的平方是 %d", n, n * n);
    return 0;
}
