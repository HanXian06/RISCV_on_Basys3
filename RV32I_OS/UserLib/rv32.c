#include "rv32.h"
#include <stdarg.h>

size_t strlen(const char *s) {
    size_t n = 0;
    while (s[n]) ++n;
    return n;
}

void *memset(void *dest, int c, size_t n) {
    unsigned char *d = dest;
    while (n--) *d++ = (unsigned char)c;
    return dest;
}

void *memcpy(void *dest, const void *src, size_t n) {
    unsigned char *d = dest;
    const unsigned char *s = src;
    while (n--) *d++ = *s++;
    return dest;
}

void *memmove(void *dest, const void *src, size_t n) {
    if ((uintptr_t)dest <= (uintptr_t)src) return memcpy(dest, src, n);
    unsigned char *d = dest;
    const unsigned char *s = src;
    while (n) { --n; d[n] = s[n]; }
    return dest;
}

int memcmp(const void *a, const void *b, size_t n) {
    const unsigned char *x = a, *y = b;
    for (size_t i = 0; i < n; ++i)
        if (x[i] != y[i]) return (int)x[i] - y[i];
    return 0;
}

static int space(char c) {
    return c == ' ' || (c >= '\t' && c <= '\r');
}

int os_read_int(int *out) {
    char buf[128];
    if (!out || readline(buf, sizeof buf) < 0) return 0;
    const char *s = buf;
    while (space(*s)) ++s;
    int neg = *s == '-';
    if (neg || *s == '+') ++s;
    if (*s < '0' || *s > '9') return 0;
    unsigned value = 0;
    do {
        unsigned digit = *s++ - '0';
        if (value > 214748364u || (value == 214748364u && digit > 7u + neg))
            return 0;
        value = value * 10u + digit;
    } while (*s >= '0' && *s <= '9');
    while (space(*s)) ++s;
    if (*s) return 0;
    *out = neg ? (int)(0u - value) : (int)value;
    return 1;
}

// 一次 puts 发送全部内容，避免多个进程输出时拆散一行。
static int format(char *buf, size_t cap, const char *fmt, va_list args) {
    size_t n = 0;
    while (*fmt) {
        char tmp[12], *end = tmp + sizeof tmp;
        const char *s;
        char ch = *fmt++;
        if (ch != '%') {
            if (n == cap-1) return -1;
            buf[n++] = ch;
            continue;
        }
        char code = *fmt++;
        if (code == 's') {
            s = va_arg(args, const char *);
            if (!s) return -1;
        } else if (code == '%' || code == 'c') {
            tmp[0] = code == '%' ? '%' : (char)va_arg(args, int);
            if (!tmp[0]) return -1;
            tmp[1] = 0;
            s = tmp;
        } else if (code == 'd' || code == 'u' || code == 'x') {
            unsigned x, base = code == 'x' ? 16u : 10u;
            int neg = 0;
            if (code == 'd') {
                int v = va_arg(args, int);
                neg = v < 0;
                x = neg ? 0u - (unsigned)v : (unsigned)v;
            } else {
                x = va_arg(args, unsigned);
            }
            *--end = 0;
            do {
                *--end = "0123456789abcdef"[x % base];
                x /= base;
            } while (x);
            if (neg) *--end = '-';
            s = end;
        } else return -1;
        while (*s) {
            if (n == cap-1) return -1;
            buf[n++] = *s++;
        }
    }
    buf[n] = 0;
    return (int)n;
}

int os_printf(const char *fmt, ...) {
    if (!fmt) return -1;
    char buf[192];
    va_list args;
    va_start(args, fmt);
    int n = format(buf, sizeof buf, fmt, args);
    va_end(args);
    if (n < 0 || puts(buf) < 0) return -1;
    return n;
}
