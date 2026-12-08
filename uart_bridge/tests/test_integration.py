import contextlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from test_elf import make_elf
from test_session import FakeFPGA


class EndToEndTests(unittest.TestCase):
    def test_elf_through_real_session_to_effective_host_result(self):
        from riscv_bridge.cli import main
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            elf = root/'input.elf'
            elf.write_bytes(make_elf())
            board = FakeFPGA(write_mode='complete')
            output = io.StringIO()
            with patch('serial.Serial',new=board.serial_factory):
                with contextlib.redirect_stdout(output),contextlib.redirect_stderr(io.StringIO()):
                    code = main(['--settings',str(root/'config.json'),'run',str(elf),'--port','COM-FAKE',
                        '--output',str(root/'out'),'--auto-return','--read-count','2','--frame-gap','0',
                        '--kind','i32','--count','2'])
            self.assertEqual(code,0,output.getvalue())
            result = json.loads(output.getvalue())
            self.assertEqual(result['values'],[-559038737,-1])
            self.assertEqual(Path(result['effective_binary_path']).read_bytes(),bytes.fromhex('EFBEADDEFFFFFFFF'))
            self.assertEqual(board.frames[0][1],3)
            self.assertEqual([f[1] for f in board.frames[-2:]],[4,5])
            self.assertEqual(sum(f[1] == 5 for f in board.frames),1)
            self.assertFalse(board.is_open)
