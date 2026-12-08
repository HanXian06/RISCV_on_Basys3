import json
import os
import subprocess
import sys
import unittest
import tempfile
import contextlib
import io
from unittest.mock import patch
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class CliTests(unittest.TestCase):
    def invoke(self, *args):
        env = dict(os.environ, PYTHONUTF8='1')
        return subprocess.run([sys.executable, '-m', 'riscv_bridge', *args], cwd=ROOT,
                              capture_output=True, stdin=subprocess.DEVNULL, text=True,
                              encoding='utf-8', env=env, timeout=20)

    def test_help_and_compiler_diagnostics_need_no_device(self):
        help_result = self.invoke('--help')
        self.assertEqual(help_result.returncode, 0, help_result.stderr)
        result = self.invoke('doctor')
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertIn('compiler_path', data)
        self.assertEqual(data['protocol']['RESET_CPU'], 3)

    def test_noninteractive_manual_mode_rejected_before_build_or_uart(self):
        result = self.invoke('run', 'not_created.cpp', '--port', 'COM99')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('自动交还', result.stderr)

    def test_doctor_uses_the_compiler_path_remembered_by_the_window(self):
        from riscv_bridge.config import Settings, save_settings
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            compiler = root/'riscv-none-elf-g++.exe'
            compiler.touch()
            settings = root/'settings.json'
            save_settings(Settings(compiler=str(compiler)), settings)
            result = self.invoke('--settings',str(settings),'doctor')
            self.assertEqual(result.returncode,0,result.stderr)
            self.assertEqual(json.loads(result.stdout)['compiler_path'],str(compiler.resolve()))

    def test_unusable_auto_output_rejected_before_compilation_and_serial(self):
        from riscv_bridge.cli import main
        with tempfile.TemporaryDirectory() as d:
            output = Path(d)/'a_file'
            output.write_text('existing file',encoding='utf-8')
            with patch('riscv_bridge.cli.prepare') as build, patch('riscv_bridge.session.run_session') as session:
                with contextlib.redirect_stdout(io.StringIO()),contextlib.redirect_stderr(io.StringIO()):
                    code = main(['--settings',str(Path(d)/'settings.json'),'run','source.cpp',
                                 '--port','COM5','--auto-return','--output',str(output)])
                self.assertEqual(code,1)
                build.assert_not_called()
                session.assert_not_called()


if __name__ == '__main__':
    unittest.main()
