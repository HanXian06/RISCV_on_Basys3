#pragma once
#include <stddef.h>
#include <stdint.h>
#include "os.h"

// 发送完整一行，支持 %d %u %x %s %c %% 。成功返回字节数（不含换行）。
// 格式错误或超过 191 字节时返回 -1，不发送半行。
int os_printf(const char *fmt, ...) __attribute__((format(printf,1,2)));

// 请求一次输入。合法时写入 *out 并返回 1，非法或溢出时原值不变，返回 0。
int os_read_int(int *out);

// 编译器复制结构体和初始化数组时也可能调用以下函数。
size_t strlen(const char *s);
void *memset(void *dest, int c, size_t n);
void *memcpy(void *dest, const void *src, size_t n);
void *memmove(void *dest, const void *src, size_t n);
int memcmp(const void *a, const void *b, size_t n);
