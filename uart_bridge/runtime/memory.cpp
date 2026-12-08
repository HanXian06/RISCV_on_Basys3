using Size = decltype(sizeof(0));
using Address = __UINTPTR_TYPE__;

extern "C" void* memcpy(void* destination, const void* source, Size size) {
    auto* out = static_cast<unsigned char*>(destination);
    const auto* in = static_cast<const unsigned char*>(source);
    for (Size i = 0; i < size; ++i) {
        out[i] = in[i];
    }
    return destination;
}

extern "C" void* memset(void* destination, int value, Size size) {
    auto* out = static_cast<unsigned char*>(destination);
    for (Size i = 0; i < size; ++i) {
        out[i] = static_cast<unsigned char>(value);
    }
    return destination;
}

extern "C" void* memmove(void* destination, const void* source, Size size) {
    auto* out = static_cast<unsigned char*>(destination);
    const auto* in = static_cast<const unsigned char*>(source);
    if (reinterpret_cast<Address>(destination) <= reinterpret_cast<Address>(source)) {
        for (Size i = 0; i < size; ++i) {
            out[i] = in[i];
        }
    } else {
        while (size != 0) {
            --size;
            out[size] = in[size];
        }
    }
    return destination;
}

extern "C" int memcmp(const void* lhs, const void* rhs, Size size) {
    const auto* left = static_cast<const unsigned char*>(lhs);
    const auto* right = static_cast<const unsigned char*>(rhs);
    for (Size i = 0; i < size; ++i) {
        int difference = left[i] - right[i];
        if (difference) {
            return difference;
        }
    }
    return 0;
}
