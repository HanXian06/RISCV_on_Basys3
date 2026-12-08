import unittest
from pathlib import Path
from subprocess import CompletedProcess
from tempfile import TemporaryDirectory
from unittest.mock import patch

from test_elf import make_elf


class CompilerDiscoveryTests(unittest.TestCase):
    def test_explicit_toolchain_root_and_executable_are_resolved(self):
        from riscv_bridge.build import discover_toolchain

        with TemporaryDirectory() as temp:
            root = Path(temp)
            binary_dir = root / "bin"
            binary_dir.mkdir()
            compiler = binary_dir / "riscv-none-elf-g++.exe"
            compiler.touch()
            self.assertEqual(discover_toolchain(root), compiler.resolve())
            self.assertEqual(discover_toolchain(compiler), compiler.resolve())

    def test_invalid_explicit_override_is_not_silently_replaced(self):
        from riscv_bridge.build import discover_toolchain

        with TemporaryDirectory() as temp:
            with self.assertRaisesRegex(ValueError, "missing-g\\+\\+"):
                discover_toolchain(Path(temp) / "missing-g++")


class BuildPipelineTests(unittest.TestCase):
    def test_build_invokes_the_cross_compiler_and_publishes_only_validated_output(self):
        from riscv_bridge.build import build_program, load_program

        def complete_compile(command, *, cwd, **kwargs):
            self.assertIn("-march=rv32i", command)
            self.assertIn("-mabi=ilp32", command)
            self.assertIn("-mno-relax", command)
            self.assertIn("-ffreestanding", command)
            self.assertIn("-nostdlib", command)
            self.assertIn("-lgcc", command)
            self.assertIn("startup.S", command)
            self.assertTrue((cwd / "rv32i.ld").is_file())
            self.assertIn("int main()", (cwd / "program.cpp").read_text(encoding="utf-8"))
            (cwd / command[command.index("-o") + 1]).write_bytes(make_elf())
            return CompletedProcess(command, 0, "compiler diagnostic\n")

        with TemporaryDirectory() as temp:
            root = Path(temp)
            compiler = root / "riscv-none-elf-g++.exe"
            compiler.touch()
            source = root / "输入 source.cpp"
            source.write_text("int main() { return 0; }\n", encoding="utf-8")
            messages = []
            with patch("riscv_bridge.build.subprocess.run", side_effect=complete_compile):
                artifact = build_program(source, root / "构建 output", compiler, messages.append)
            self.assertEqual(load_program(artifact.elf_path).dmem_words, artifact.dmem_words)
            self.assertEqual(artifact.dmem_words[0x400], 0x00563412)
            self.assertIn("compiler diagnostic", messages)

    def test_build_reports_compiler_diagnostics(self):
        from riscv_bridge.build import build_program

        with TemporaryDirectory() as temp:
            root = Path(temp)
            compiler = root / "riscv-none-elf-g++.exe"
            compiler.touch()
            source = root / "bad.cpp"
            source.write_text("int main() {\n", encoding="utf-8")
            failure = CompletedProcess([], 1, "bad.cpp: error: expected '}'\n")
            with patch("riscv_bridge.build.subprocess.run", return_value=failure):
                with self.assertRaisesRegex(RuntimeError, "bad.cpp: error"):
                    build_program(source, root / "build", compiler)
            self.assertFalse((root / "build" / "program.elf").exists())


class GccBuildTests(unittest.TestCase):
    def setUp(self):
        from riscv_bridge.build import discover_toolchain

        try:
            self.compiler = discover_toolchain()
        except RuntimeError as error:
            self.skipTest(str(error))

    def test_demo_compiles_and_reserves_finished_instruction_and_result_words(self):
        from riscv_bridge.build import build_program

        example = Path(__file__).resolve().parents[1] / "examples" / "sum.cpp"
        with TemporaryDirectory() as temp:
            artifact = build_program(example, Path(temp), compiler=self.compiler)
            self.assertTrue(artifact.elf_path.is_file())
            self.assertIn(0, artifact.imem_words)
            self.assertEqual(artifact.imem_words[0x3FF], 0x6F)
            self.assertEqual(artifact.read_addr, 0x1E00)
            self.assertEqual(artifact.read_count, 512)
            self.assertEqual(artifact.dmem_words[0x1E00], 0)

    def test_compiles_with_real_gcc_and_exports_rodata_data_and_bss(self):
        from riscv_bridge.build import build_program

        with TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / "源码 with spaces.cpp"
            source.write_text(
                'static const unsigned table[] = {0x13579bdfu, 0x2468ace0u};\n'
                'volatile unsigned seed = 0x89abcdefu;\n'
                'volatile unsigned scratch;\n'
                'volatile unsigned result __attribute__((section(".result")));\n'
                'int main() { scratch = seed; result = scratch + table[seed & 1u]; return 0; }\n',
                encoding="utf-8",
            )
            artifact = build_program(source, root / "构建 with spaces", self.compiler)
            self.assertEqual(artifact.dmem_words[0x400], 0x13579BDF)
            self.assertEqual(artifact.dmem_words[0x401], 0x2468ACE0)
            self.assertEqual(artifact.dmem_words[0x402], 0x89ABCDEF)
            self.assertEqual(artifact.dmem_words[0x403], 0)

    def test_linker_rejects_static_storage_reaching_the_stack(self):
        from riscv_bridge.build import build_program

        with TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / "large.cpp"
            source.write_text('volatile char huge[0x5801];\n'
                              'int main() { huge[0] = 1; return 0; }\n', encoding="utf-8")
            with self.assertRaisesRegex(RuntimeError, r"(?i)DMEM|\.bss|static"):
                build_program(source, root / "build", self.compiler)
