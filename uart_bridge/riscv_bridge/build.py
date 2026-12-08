"""Invoke an existing RISC-V bare-metal G++ and validate its linked images."""

from dataclasses import dataclass, replace
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import shutil
import subprocess

from .elf import RESULT_WORD_ADDR, RESULT_WORD_COUNT, load_elf


PROJECT_ROOT = Path(__file__).resolve().parents[1]
RUNTIME = PROJECT_ROOT / "runtime"
COMPILER_NAMES = (
    "riscv32-unknown-elf-g++",
    "riscv64-unknown-elf-g++",
    "riscv-none-elf-g++",
    "riscv-none-embed-g++",
    "riscv32-none-elf-g++",
    "riscv64-none-elf-g++",
)
COMPILER_FILES = tuple(filename for name in COMPILER_NAMES for filename in (name + ".exe", name))


@dataclass(frozen=True)
class BuildResult:
    elf_path: Path
    imem_words: dict[int, int]
    dmem_words: dict[int, int]
    read_addr: int
    read_count: int
    metadata: dict


def _compiler_in_directory(directory):
    for binary_dir in (directory, directory / "bin"):
        for name in COMPILER_FILES:
            candidate = binary_dir / name
            if candidate.is_file():
                return candidate.resolve()
    return None


def discover_toolchain(explicit=None) -> Path:
    """Find G++ by configured file or directory, PATH, or project toolchains."""
    if explicit is not None and str(explicit).strip():
        location = Path(explicit).expanduser()
        if location.is_file():
            return location.resolve()
        if location.is_dir():
            match = _compiler_in_directory(location)
            if match is not None:
                return match
        elif location.parent == Path(".") and (match := shutil.which(str(explicit))):
            return Path(match).resolve()
        raise ValueError(f"RISC-V G++ was not found at {location}. Select the compiler executable or its toolchain directory.")

    for name in COMPILER_NAMES:
        if match := shutil.which(name):
            return Path(match).resolve()
    toolchains = PROJECT_ROOT / "toolchains"
    for directory in (toolchains, *sorted(toolchains.glob("*/")), *sorted(toolchains.glob("*/*/bin/"))):
        if match := _compiler_in_directory(directory):
            return match
    raise RuntimeError(
        "RISC-V bare-metal G++ was not found. Configure the compiler executable or toolchain directory "
        "in the application, pass --compiler, or put the compiler on PATH. It must support RV32I/ILP32."
    )


def load_program(elf_path: Path) -> BuildResult:
    """Validate an existing ELF using the same checks as a fresh build."""
    path = Path(elf_path).expanduser().resolve()
    image = load_elf(path)
    return BuildResult(
        path, image.imem_words, image.dmem_words, RESULT_WORD_ADDR, RESULT_WORD_COUNT,
        {"architecture": "rv32i", "abi": "ilp32", "entry": 0, "sections": image.sections},
    )


def _tool_path(path: Path) -> str:
    # Use an existing Windows short path for toolchains that use narrow filenames.
    value = str(path)
    if os.name == "nt" and not value.isascii():
        import ctypes

        get_short_path_name = ctypes.windll.kernel32.GetShortPathNameW
        get_short_path_name.argtypes = (ctypes.c_wchar_p, ctypes.c_wchar_p, ctypes.c_ulong)
        get_short_path_name.restype = ctypes.c_ulong
        length = get_short_path_name(value, None, 0)
        if length:
            buffer = ctypes.create_unicode_buffer(length)
            copied = get_short_path_name(value, buffer, length)
            if 0 < copied < length:
                return buffer.value
    return value


def _compiler_command(compiler: Path, include_dir: Path):
    return [
        _tool_path(compiler),
        "-march=rv32i", "-mabi=ilp32", "-mlittle-endian", "-mstrict-align", "-mno-relax",
        "-std=c++17", "-Os", "-ffreestanding", "-fno-exceptions", "-fno-rtti",
        "-fno-unwind-tables", "-fno-asynchronous-unwind-tables", "-fno-threadsafe-statics",
        "-fno-stack-protector", "-fno-pic", "-fno-pie", "-fno-jump-tables",
        "-fno-tree-loop-distribute-patterns", "-ffunction-sections", "-fdata-sections",
        "-nostdlib", "-static", "-no-pie", "-iquote", _tool_path(include_dir),
        "-Wl,-T,rv32i.ld,--gc-sections,--no-relax,--build-id=none",
        "startup.S", "program.cpp", "memory.cpp", "-lgcc", "-o", "program.elf",
    ]


def build_program(source: Path, build_dir: Path, compiler=None, log=None) -> BuildResult:
    """Compile one freestanding C++ source and publish its validated ELF."""
    source = Path(source).expanduser().resolve()
    if not source.is_file():
        raise ValueError(f"C++ source file does not exist: {source}")
    if source.suffix.lower() not in (".cpp", ".cc", ".cxx", ".c++") and source.suffix != ".C":
        raise ValueError(f"Expected a C++ source file: {source}")
    compiler_path = discover_toolchain(compiler)
    build_dir = Path(build_dir).expanduser().resolve()
    command = _compiler_command(compiler_path, source.parent)
    if log is not None:
        log(f"G++ {compiler_path} · RV32I/ILP32 · {source}")

    try:
        build_dir.mkdir(parents=True, exist_ok=True)
        with TemporaryDirectory(prefix="compile_", dir=build_dir) as temp:
            scratch = Path(temp)
            # Keep arguments for temporary input/output files ASCII and relative.
            shutil.copyfile(source, scratch / "program.cpp")
            for name in ("startup.S", "rv32i.ld", "memory.cpp"):
                shutil.copyfile(RUNTIME / name, scratch / name)
            environment = os.environ.copy()
            if os.name == "nt":
                environment.update(TEMP=".", TMP=".", TMPDIR=".")
            process = subprocess.run(
                command, cwd=scratch, env=environment, stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT, text=True, errors="replace",
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0), check=False,
            )
            diagnostics = process.stdout.strip()
            if diagnostics and log is not None:
                for line in diagnostics.splitlines():
                    log(line)
            if process.returncode:
                detail = f"\n{diagnostics}" if diagnostics else ""
                raise RuntimeError(f"RISC-V G++ exited with code {process.returncode}.{detail}")

            staged_elf = scratch / "program.elf"
            artifact = load_program(staged_elf)
            output = build_dir / "program.elf"
            staged_elf.replace(output)
    except OSError as error:
        raise RuntimeError(f"Could not build {source} with {compiler_path}: {error}") from error

    return replace(artifact, elf_path=output, metadata={
        **artifact.metadata, "source": str(source), "compiler": str(compiler_path),
    })
