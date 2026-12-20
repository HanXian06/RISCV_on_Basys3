#include "rv32.h"

// 反复 run 同一编号会接着计数。删除并重新安装后从 1 开始。
int main(void) {
    unsigned *count = persistent_alloc(1, sizeof *count);
    if (!count) {
        puts("无法打开存档");
        return 1;
    }
    ++*count;
    persistent_sync();
    os_printf("这是第 %u 次运行", *count);
    return 0;
}
