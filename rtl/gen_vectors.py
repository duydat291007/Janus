"""Record every Janus hart in every test, for tick-exact replay against the RTL.

Run from the project root: python3 rtl/gen_vectors.py <output-dir>
"""
import contextlib
import io
import os
import sys

sys.path.insert(0, os.getcwd())

import encode  # noqa: E402
import janus  # noqa: E402
import test_can  # noqa: E402
import test_janus  # noqa: E402
import test_onewire  # noqa: E402
import test_adversary  # noqa: E402
import test_usb  # noqa: E402
import test_swd  # noqa: E402
import test_lin  # noqa: E402
import test_ps2  # noqa: E402
from janus import RESTART, STOP, Hart  # noqa: E402


class RecHart(Hart):
    live = []

    def __init__(self, prog, role, bus, addr=None, tx=(), fault=None):
        super().__init__(prog, role, bus, addr, tx, fault)
        self.rec_fault = 0 if fault is None or fault > 0xFFF else 0x8000 | fault
        # Every entry the host adds, with the tick it arrives on, and the queue
        # as the last tick left it.
        self.rows, self.pushed, self.q_seen = [], [], []
        self.rx_hash, self.seen_hash, self.rx_n, self.seen_n = 0, 0, 0, 0
        self.pin_list = list(prog.pins)
        self.rec_role, self.rec_addr = role, addr
        RecHart.live.append(self)

    def _bitmask(self, test):
        return sum(1 << i for i, p in enumerate(self.pin_list) if test(p))

    def log_pushes(self):
        """Between ticks the host only adds to the queue, so whatever is past
        the entries the last tick left is new and arrives on the coming tick."""
        q = list(self.tx_q)
        assert q[:len(self.q_seen)] == self.q_seen, "the queue changed between ticks"
        self.pushed += [(len(self.rows), item) for item in q[len(self.q_seen):]]

    def tick(self):
        wires = self._bitmask(lambda p: self.bus.wire[p]) | (0xFF << len(self.pin_list)) & 0xFF
        self.log_pushes()
        super().tick()
        self.q_seen = list(self.tx_q)
        rx, seen = list(self.rx_q), list(self.seen)
        for byte in rx[self.rx_n:]:
            self.rx_hash = (self.rx_hash * 31 + byte) & 0xFFFF
        for byte in seen[self.seen_n:]:
            self.seen_hash = (self.seen_hash * 31 + byte) & 0xFFFF
        self.rx_n, self.seen_n = len(rx), len(seen)
        oe = self._bitmask(lambda p: self.out.get(p) is not None)
        ov = self._bitmask(lambda p: self.out.get(p) == 1)
        self.rows.append(f"{wires:02x}{oe:02x}{ov:02x}{self.violations & 0xFF:02x}"
                         f"{self.rx_hash:04x}")


def tx_entry(item):
    if item is STOP:
        return 1 << 8
    if item is RESTART:
        return 2 << 8
    return item


def write_hart(hart, base):
    prog = hart.prog
    with open(base + ".prog", "w") as f:
        f.writelines(f"{w:08x}\n" for w in encode.assemble(prog))
    hart.log_pushes()   # entries added after the last tick never arrive
    assert len(hart.pushed) <= 4096, "more entries than the replay holds"
    with open(base + ".tx", "w") as f:
        # Each entry with the tick it arrives on in front.
        f.writelines(f"{t:08x}{tx_entry(i):03x}\n" for t, i in hart.pushed or [(0, 0)])
    with open(base + ".vec", "w") as f:
        f.write("\n".join(hart.rows) + "\n")
    od = sum(1 << i for i, p in enumerate(hart.pin_list) if prog.pins[p])
    used = (1 << len(hart.pin_list)) - 1
    ticks = len(hart.rows)
    first = hart.pushed[0][0] if hart.pushed else 0
    meta = [encode.ROLE[hart.rec_role], hart.rec_addr or 0, used << 8 | od, ticks & 0xFFFF,
            len(hart.pushed), *encode.config_words(prog), hart.seen_hash,
            first & 0xFFFF, first >> 16, ticks >> 16,   # the first entry's tick
            hart.cfg["div"],   # the prescaler the program leaves set
            hart.rec_fault,    # the adversary's fault register
            int(hart.arb_lost),   # at the end: lost arbitration at some point
            len(hart.tx_q)]       # at the end: entries still queued to send
    with open(base + ".meta", "w") as f:
        f.writelines(f"{w:04x}\n" for w in meta)


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for module in (test_janus, test_onewire, test_can, test_usb, test_adversary, test_swd,
                   test_lin, test_ps2):
        module.Hart = RecHart
    test_usb.TRIALS, test_usb.RANDOM_PAYLOADS = 30, 5   # keeps the replay short
    test_adversary.STEP = 6
    cases = list(test_janus.TESTS)
    cases += [(f.__name__, f, ()) for f in test_onewire.TESTS]
    cases += [(f.__name__, f, ()) for f in test_can.TESTS]
    cases += [(f.__name__, f, ()) for f in test_usb.TESTS]
    cases += [(f.__name__, f, ()) for f in test_adversary.TESTS]
    cases += [(f.__name__, f, ()) for f in test_swd.TESTS]
    cases += [(f.__name__, f, ()) for f in test_lin.TESTS]
    cases += [(f.__name__, f, ()) for f in test_ps2.TESTS]
    written = 0
    for name, fn, args in cases:
        RecHart.live = []
        with contextlib.redirect_stdout(io.StringIO()):
            fn(*args)
        for i, hart in enumerate(RecHart.live):
            if hart.rows:
                write_hart(hart, os.path.join(out, f"{written:04d}"))
                written += 1
                print(f"{written - 1:04d} {hart.prog.name} {hart.rec_role} {name} "
                      f"{len(hart.rows)}")


if __name__ == "__main__":
    main()
