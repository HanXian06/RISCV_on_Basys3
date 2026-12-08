// With the default input, this writes 55 at DMEM byte address 0x7800.
volatile unsigned limit = 10;
volatile unsigned result __attribute__((section(".result")));

int main() {
    const unsigned count = limit;
    unsigned sum = 0;
    for (unsigned i = 0; i < count; ++i) {
        sum += i + 1;
    }
    result = sum;
    return 0;
}
