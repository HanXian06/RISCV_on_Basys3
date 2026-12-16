#include "rv32.h"

// 不请求输入，也不主动让出时间片。每算完 2500 万项报告一次进度。
// unsigned 在 RV32I 上为 32 位，相加溢出时自然保留低 32 位。
int main(void) {
    const int pid = getpid();
    unsigned a = 0, b = 1;
    os_printf("longrun [pid %d] 0%%", pid);
    for (unsigned block = 1; block <= 20; ++block) {
        for (unsigned i = 0; i < 25000000u; ++i) {
            unsigned next = a + b;
            a = b;
            b = next;
        }
        os_printf("longrun [pid %d] %u%%", pid, block * 5u);
    }

    // F(0)=0，F(1)=1。用独立算法预先算出的结果检查计算是否正确。
    if (a != 0x7d65efc5u) {
        os_printf("longrun [pid %d] FAIL 0x%x", pid, a);
        return 1;
    }
    os_printf("longrun [pid %d] OK 0x%x", pid, a);
    return 0;
}
