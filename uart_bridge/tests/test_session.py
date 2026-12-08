import threading
import time
import unittest

from riscv_bridge.session import run_session


EXPECTED_UPLOAD = [
    "AA 03 00 00 00 00 00 00 03",
    "AA 01 00 00 13 00 00 00 14",
    "AA 01 03 00 00 00 AA 00 AE",
    "AA 01 FF 03 6F 00 00 00 72",
    "AA 02 00 04 44 33 22 11 B0",
    "AA 02 00 1E 00 00 00 00 20",
    "AA 04 00 00 00 00 00 00 04",
    "AA 05 00 1E 02 00 00 00 25",
]
FIRST_REPLY = bytes.fromhex("AA 05 00 1E EF BE AD DE 5B")
SECOND_REPLY = bytes.fromhex("AA 05 01 1E FF FF FF FF 20")


class FakeFPGA:
    def __init__(
        self, replies=FIRST_REPLY + SECOND_REPLY, write_mode="fragmented", on_read=None,
        previous_replies=b"",
    ):
        self.replies = replies
        self.previous_replies = previous_replies
        self.write_mode = write_mode
        self.on_read = on_read
        self.is_open = False
        self.dtr = True
        self.rts = True
        self.port = None
        self.out_waiting = 0
        self.serial_options = None
        self.open_state = None
        self.clear_order = []
        self.frames = []
        self.pending = bytearray()
        self.input = bytearray(b"stale")
        self.flushes = 0
        self.write_calls = 0

    def serial_factory(self, **options):
        self.serial_options = options.copy()
        self.port = options["port"]
        self.timeout = options["timeout"]
        self.write_timeout = options["write_timeout"]
        return self

    def open(self):
        self.open_state = (self.port, self.dtr, self.rts)
        self.is_open = True

    def close(self):
        self.is_open = False

    def reset_input_buffer(self):
        self.clear_order.append(("input", len(self.frames), self.flushes))
        self.input.clear()

    def reset_output_buffer(self):
        self.clear_order.append(("output", len(self.frames), self.flushes))
        self.pending.clear()

    def write(self, data):
        self.write_calls += 1
        if self.write_mode == "stall" or (self.write_mode == "fragmented" and self.write_calls % 4 == 1):
            return 0
        accepted = min(len(data), 4)
        self.pending.extend(data[:accepted])
        if len(self.pending) == 9:
            frame = bytes(self.pending)
            self.frames.append(frame)
            self.pending.clear()
            if frame[1] == 5:
                self.input.extend(self.replies)
        return accepted

    def flush(self):
        self.flushes += 1
        if self.flushes == 2:
            self.input.extend(self.previous_replies)

    def read(self, size):
        if self.on_read is not None:
            self.on_read()
        length = min(size, len(self.input), 3)
        data = bytes(self.input[:length])
        del self.input[:length]
        return data


class SessionTests(unittest.TestCase):
    def run_on(self, fpga, **options):
        defaults = {
            "imem_words": {3: 0x00AA0000, 0x3FF: 0x6F, 0: 0x13},
            "dmem_words": {0x1E00: 0, 0x400: 0x11223344},
            "read_addr": 0x1E00,
            "read_count": 2,
            "port": "COM-FAKE",
            "timeout": 0.1,
            "frame_gap": 0,
            "serial_factory": fpga.serial_factory,
        }
        return run_session(**(defaults | options))

    def test_serializes_one_complete_job_and_collects_fragmented_binary_replies(self):
        fpga = FakeFPGA()
        data = self.run_on(fpga)
        self.assertEqual(data, b"\xEF\xBE\xAD\xDE\xFF\xFF\xFF\xFF")
        self.assertEqual(fpga.frames, [bytes.fromhex(frame) for frame in EXPECTED_UPLOAD])
        self.assertEqual(fpga.flushes, 8)
        self.assertEqual(fpga.clear_order, [("input", 0, 0), ("output", 0, 0), ("input", 6, 6)])
        self.assertFalse(fpga.is_open)

    def test_discards_previous_job_replies_that_arrive_during_upload(self):
        fpga = FakeFPGA(previous_replies=bytes.fromhex(
            "AA 05 00 1E 7B 00 00 00 9E AA 05 01 1E C8 01 00 00 ED"
        ))
        data = self.run_on(fpga)
        self.assertEqual(data, b"\xEF\xBE\xAD\xDE\xFF\xFF\xFF\xFF")
        self.assertEqual(fpga.frames, [bytes.fromhex(frame) for frame in EXPECTED_UPLOAD])

    def test_opens_a_raw_8n1_port_with_modem_control_lines_inactive(self):
        fpga = FakeFPGA()
        self.run_on(fpga)
        self.assertEqual(fpga.open_state, ("COM-FAKE", False, False))
        config = fpga.serial_options
        self.assertIsNone(config["port"])
        self.assertEqual((config["baudrate"], config["bytesize"], config["parity"], config["stopbits"]),
                         (1000000, 8, "N", 1))
        self.assertEqual((config["xonxoff"], config["rtscts"], config["dsrdtr"]),
                         (False, False, False))
        self.assertGreater(config["write_timeout"], 0)
        self.assertLess(config["write_timeout"], 10)

    def test_validates_the_entire_job_before_constructing_the_port(self):
        invalid = [
            {"dmem_words": {0x400: 0, 0x2000: 1}},
            {"imem_words": {0x400: 1}},
            {"imem_words": {0x3FF: 0}},
            {"dmem_words": {0x400: 2**32}},
            {"read_addr": 0x1FFF, "read_count": 2},
            {"read_count": 0},
            {"baud": 0},
            {"frame_gap": float("nan")},
            {"timeout": float("inf")},
        ]
        for options in invalid:
            fpga = FakeFPGA()
            with self.subTest(options=options), self.assertRaises(ValueError):
                self.run_on(fpga, **options)
            self.assertIsNone(fpga.serial_options)

    def test_rejects_a_bad_reply_without_resending_read(self):
        invalid_replies = [
            ("checksum", bytes.fromhex("AA 05 01 1E FF FF FF FF 21")),
            ("address", bytes.fromhex("AA 05 02 1E FF FF FF FF 21")),
            ("command", bytes.fromhex("AA 01 01 1E FF FF FF FF 1C")),
            ("header", bytes.fromhex("A9 05 01 1E FF FF FF FF 20")),
        ]
        for reason, reply in invalid_replies:
            fpga = FakeFPGA(replies=FIRST_REPLY + reply)
            with self.subTest(reason=reason), self.assertRaisesRegex(RuntimeError, reason):
                self.run_on(fpga)
            self.assertEqual(fpga.frames.count(bytes.fromhex(EXPECTED_UPLOAD[-1])), 1)
            self.assertFalse(fpga.is_open)

    def test_partial_reply_times_out_without_resending_read(self):
        fpga = FakeFPGA(replies=FIRST_REPLY + SECOND_REPLY[:4])
        with self.assertRaisesRegex(RuntimeError, r"timed out.*1 of 2"):
            self.run_on(fpga, timeout=0.025)
        self.assertEqual(fpga.frames.count(bytes.fromhex(EXPECTED_UPLOAD[-1])), 1)
        self.assertFalse(fpga.is_open)

    def test_write_stall_does_not_start_the_cpu(self):
        fpga = FakeFPGA(write_mode="stall")
        with self.assertRaisesRegex(RuntimeError, "write.*timed out"):
            self.run_on(fpga)
        self.assertEqual(fpga.frames, [])
        self.assertFalse(fpga.is_open)

    def test_stalled_output_buffer_does_not_send_the_next_command(self):
        fpga = FakeFPGA()
        fpga.out_waiting = 1
        with self.assertRaisesRegex(RuntimeError, "output buffer.*drain"):
            self.run_on(fpga)
        self.assertEqual(fpga.frames, [bytes.fromhex(EXPECTED_UPLOAD[0])])
        self.assertFalse(fpga.is_open)

    def test_write_deadline_scales_for_a_slow_wire(self):
        fpga = FakeFPGA()
        self.run_on(fpga, baud=300)
        self.assertGreater(fpga.serial_options["write_timeout"], 0.3)

    def test_does_not_accept_a_final_reply_delivered_after_the_deadline(self):
        reads = 0

        def delay_last_chunk():
            nonlocal reads
            reads += 1
            if reads == 3:
                time.sleep(0.045)

        fpga = FakeFPGA(replies=FIRST_REPLY, on_read=delay_last_chunk)
        with self.assertRaisesRegex(RuntimeError, r"timed out.*0 of 1"):
            self.run_on(fpga, timeout=0.025, read_count=1)
        self.assertFalse(fpga.is_open)

    def test_cancels_while_receiving_and_closes_the_port(self):
        cancel = threading.Event()
        fpga = FakeFPGA(on_read=cancel.set)
        with self.assertRaisesRegex(RuntimeError, "cancelled"):
            self.run_on(fpga, cancel_event=cancel)
        self.assertEqual(fpga.frames.count(bytes.fromhex(EXPECTED_UPLOAD[-1])), 1)
        self.assertFalse(fpga.is_open)

    def test_pre_cancel_does_not_construct_the_port(self):
        cancel = threading.Event()
        cancel.set()
        fpga = FakeFPGA()
        with self.assertRaisesRegex(RuntimeError, "cancelled"):
            self.run_on(fpga, cancel_event=cancel)
        self.assertIsNone(fpga.serial_options)

    def test_read_eof_is_reported_and_does_not_retry(self):
        def disconnect():
            raise EOFError("serial unplugged")

        fpga = FakeFPGA(on_read=disconnect)
        with self.assertRaisesRegex(RuntimeError, "serial unplugged"):
            self.run_on(fpga)
        self.assertEqual(fpga.frames.count(bytes.fromhex(EXPECTED_UPLOAD[-1])), 1)
        self.assertFalse(fpga.is_open)
