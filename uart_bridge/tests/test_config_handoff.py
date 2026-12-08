import json
import tempfile
import unittest
import concurrent.futures
import threading
from unittest.mock import patch
from pathlib import Path

from riscv_bridge.config import Settings, load_settings, save_settings, atomic_write
from riscv_bridge.handoff import publish_handoff, apply_inputs


class ConfigTests(unittest.TestCase):
    def test_preferences_survive_restart(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'settings.json'
            s = Settings(port='COM8', baud=115200, save_dir=d, auto_return=True)
            save_settings(s, p)
            loaded = load_settings(p)
            self.assertEqual((loaded.port, loaded.baud, loaded.auto_return), ('COM8', 115200, True))

    def test_rejects_invalid_settings_before_device_access(self):
        with self.assertRaises(ValueError):
            Settings(baud=0).validate()
        with self.assertRaises(ValueError):
            Settings(read_addr=8191, read_count=2).validate()

    def test_missing_settings_uses_defaults(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(load_settings(Path(d) / 'absent.json').read_addr, 0x1E00)


class HandoffTests(unittest.TestCase):
    def test_only_selected_values_are_handed_to_cpp(self):
        with tempfile.TemporaryDirectory() as d:
            payload = bytes.fromhex('00000000 ffffffff 07000000')
            saved = {'directory': Path(d), 'binary_path': Path(d)/'result.bin',
                     'json_path': Path(d)/'result.json',
                     'decoded': {'kind':'i32','offset':4,'byte_count':8,'count':2,'values':[-1,7]}}
            out = publish_handoff(payload, saved, Path(d))
            self.assertEqual(Path(out['effective_binary_path']).read_bytes(), payload[4:])
            record = json.loads((Path(d)/'latest_result.json').read_text(encoding='utf-8'))
            self.assertTrue(record['ok'])
            self.assertEqual(record['values'], [-1,7])
            self.assertEqual(out['values'], [-1,7])

    def test_history_and_failed_publication_cannot_change_previous_effective_data(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            def saved(number):
                run = root / str(number)
                run.mkdir()
                return {'directory':run,'binary_path':run/'result.bin','json_path':run/'result.json',
                        'decoded':{'kind':'u32','offset':0,'byte_count':4,'count':1,'values':[number]}}
            first = publish_handoff(bytes.fromhex('01000000'),saved(1),root)
            second = publish_handoff(bytes.fromhex('02000000'),saved(2),root)
            self.assertEqual(Path(first['effective_binary_path']).read_bytes(),bytes.fromhex('01000000'))
            real_write = atomic_write
            def failing_write(path,data):
                if Path(path).name == 'latest_result.json':
                    raise OSError('injected publish failure')
                return real_write(path,data)
            with patch('riscv_bridge.handoff.atomic_write',side_effect=failing_write):
                with self.assertRaises(OSError):
                    publish_handoff(bytes.fromhex('03000000'),saved(3),root)
            current = json.loads((root/'latest_result.json').read_text(encoding='utf-8'))
            self.assertEqual(current['values'],[2])
            self.assertEqual(Path(current['effective_binary_path']).read_bytes(),bytes.fromhex('02000000'))

    def test_concurrent_atomic_writes_use_separate_temporary_files(self):
        import os
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/'publish.json'
            barrier = threading.Barrier(2)
            seen = set()
            lock = threading.Lock()
            original = os.replace
            def synchronized_replace(source,target):
                with lock:
                    first_attempt = str(source) not in seen
                    seen.add(str(source))
                if first_attempt:
                    barrier.wait(timeout=5)
                return original(source,target)
            with patch('riscv_bridge.config.os.replace',side_effect=synchronized_replace):
                with concurrent.futures.ThreadPoolExecutor(2) as executor:
                    futures = [executor.submit(atomic_write,path,data) for data in (b'first',b'second')]
                    for future in futures:
                        future.result(timeout=8)
            self.assertIn(path.read_bytes(),(b'first',b'second'))

    def test_atomic_write_retries_a_short_windows_sharing_violation(self):
        import os
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/'settings.json'
            original = os.replace
            attempts = []
            def replace_after_release(source,target):
                attempts.append(1)
                if len(attempts) == 1:
                    raise PermissionError('temporary sharing violation')
                return original(source,target)
            with patch('riscv_bridge.config.os.replace',side_effect=replace_after_release):
                atomic_write(path,b'complete')
            self.assertEqual(path.read_bytes(),b'complete')

    def test_inputs_use_explicit_byte_addresses_and_leave_original_image(self):
        original = {0x400: 0}
        result = apply_inputs(original, {'writes':[{'address':0x1000,'type':'i32','values':[-1,7]}]})
        self.assertEqual(result[0x400], 0xFFFFFFFF)
        self.assertEqual(result[0x401], 7)
        self.assertEqual(original[0x400], 0)
        with self.assertRaises(ValueError):
            apply_inputs(original, {'writes':[{'address':0x7800,'type':'u32','values':[1]}]})


if __name__ == '__main__':
    unittest.main()
