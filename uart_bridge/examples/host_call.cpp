// Native Windows caller, NOT an FPGA RV32I program. Build with a Windows C++17 compiler.
// Usage: host_call.exe PYTHON_EXE BRIDGE_DIRECTORY FPGA_SOURCE_CPP COM_PORT OUTPUT_PARENT
#include <windows.h>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <string>

static std::wstring quote(const std::wstring& value) {
    std::wstring out = L"\"";
    unsigned slashes = 0;
    for (wchar_t c : value) {
        if (c == L'\\') { ++slashes; continue; }
        out.append(c == L'\"' ? slashes * 2 + 1 : slashes, L'\\');
        out += c;
        slashes = 0;
    }
    out.append(slashes * 2, L'\\');
    return out + L"\"";
}

int wmain(int argc, wchar_t** argv) {
    if (argc != 6) {
        std::cerr << "Arguments: python bridge_directory source.cpp COM_port output_parent\n";
        return 2;
    }
    try {
        namespace fs = std::filesystem;
        fs::path job;
        for (unsigned attempt = 0; attempt < 100; ++attempt) {
            job = fs::path(argv[5]) / (L"caller-" + std::to_wstring(GetCurrentProcessId()) +
                  L"-" + std::to_wstring(GetTickCount64()) + L"-" + std::to_wstring(attempt));
            fs::create_directories(job.parent_path());
            if (fs::create_directory(job)) break;
            if (attempt == 99) throw std::runtime_error("Cannot create a unique job directory");
        }
        std::wstring command = quote(argv[1]) + L" -B -m riscv_bridge run " + quote(argv[3]) +
            L" --port " + quote(argv[4]) + L" --auto-return --output " + quote(job.wstring()) +
            L" --kind u32 --offset 0 --count 1";
        STARTUPINFOW startup{};
        startup.cb = sizeof(startup);
        PROCESS_INFORMATION process{};
        // No shell: quoted filenames cannot become shell commands.
        if (!CreateProcessW(nullptr, command.data(), nullptr, nullptr, FALSE, 0, nullptr,
                            argv[2], &startup, &process)) {
            throw std::runtime_error("Failed to launch Python bridge");
        }
        WaitForSingleObject(process.hProcess, INFINITE);
        DWORD code = 1;
        GetExitCodeProcess(process.hProcess, &code);
        CloseHandle(process.hThread);
        CloseHandle(process.hProcess);
        if (code != 0) {
            std::cerr << "Bridge failed; old results will not be consumed. Exit=" << code << '\n';
            return 1;
        }
        fs::path effective;
        for (const auto& entry : fs::directory_iterator(job)) {
            if (entry.is_directory() && fs::exists(entry.path()/"effective.bin")) {
                if (!effective.empty()) throw std::runtime_error("More than one result in this job");
                effective = entry.path()/"effective.bin";
            }
        }
        std::ifstream input(effective, std::ios::binary);
        unsigned char bytes[4]{};
        if (!input.read(reinterpret_cast<char*>(bytes),4)) throw std::runtime_error("Missing effective u32 value");
        const std::uint32_t value = std::uint32_t(bytes[0]) | (std::uint32_t(bytes[1])<<8) |
            (std::uint32_t(bytes[2])<<16) | (std::uint32_t(bytes[3])<<24);
        std::cout << "FPGA result: " << value << '\n';
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
