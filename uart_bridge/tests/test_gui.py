import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock

from riscv_bridge.gui import BridgeWindow


class GuiTests(unittest.TestCase):
    def test_selecting_a_new_build_cannot_handoff_the_previous_result(self):
        import tkinter as tk
        try:
            root = tk.Tk()
        except tk.TclError as exc:
            self.skipTest(str(exc))
        root.withdraw()
        try:
            with tempfile.TemporaryDirectory() as directory:
                app = BridgeWindow(root,Path(directory)/'settings.json',smoke_test=True)
                app.source.set('next.cpp')
                app.artifact = object()
                app.payload = b'previous result'
                app.saved = {'old':True}
                app.delivered = True
                app.worker = Mock()
                app.build()
                self.assertIsNone(app.artifact)
                self.assertIsNone(app.payload)
                self.assertIsNone(app.saved)
                self.assertFalse(app.delivered)
        finally:
            root.destroy()
