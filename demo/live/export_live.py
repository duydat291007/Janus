"""Export the protocol programs for the live demo, and record every hart the
tests run for check_replay.js.

Run from the project root:
  python demo/live/export_live.py                  writes demo/live/programs.js, and
                                                   index.html: page.html in a full
                                                   HTML document, to open from disk
  python demo/live/export_live.py --replay DIR     also records every hart in
                                                   every test into DIR/harts.jsonl

A program becomes {name, pins, code, labels, traps, holds}: code is a list of
{op, args}, tokens are the strings "STOP" and "RESTART", tuples are lists.
A recorded hart holds its program, role, address, fault and queue, the wires
it saw before each tick and, after each tick, its drive on each pin, its
violations, role, arbitration flag, and how many bytes it has stored and
logged; and at the end the bytes themselves. If a test adds to the hart's
queue during the run, the new queue is recorded on the tick it appears.
"""
import contextlib
import io
import json
import os
import sys

sys.path.insert(0, os.getcwd())

import janus  # noqa: E402
import protocols as p  # noqa: E402
from janus import Hart, Token  # noqa: E402

# The demo's programs, at the timings the tests use.
DEMO = [
    ("UART", lambda: p.uart(16), "One wire, a start bit, 8 data bits LSB first and a stop bit."),
    ("SPI", lambda: p.spi(8), "Chip select, a clock and a data line each way, MSB first."),
    ("I2C", lambda: p.i2c(16), "Two open-drain wires: an address, acknowledgements and data."),
    ("1-Wire", lambda: p.onewire(), "One open-drain wire timed by pulse width: reset, presence, slots."),
    ("CAN", lambda: p.can(16), "One open-drain bus with arbitration, bit stuffing and a CRC-15."),
    ("USB", lambda: p.usb(16), "Low-speed USB on D+/D-: NRZI, bit stuffing, CRC16 and handshakes."),
    ("SWD", lambda: p.swd(8), "ARM Serial Wire Debug: requests, acknowledgements, 32-bit reads and writes."),
    ("LIN", lambda: p.lin(16), "The car bus: a break, a sync byte and an identifier, then one node's answer."),
    ("PS/2", lambda: p.ps2(), "The keyboard port: the device drives the clock, and either side may start."),
]


def plain(value):
    if isinstance(value, Token):
        return value.name
    if isinstance(value, (list, tuple)):
        return [plain(v) for v in value]
    if isinstance(value, dict):
        return {k: plain(v) for k, v in value.items()}
    return value


def export(prog):
    return {
        "name": prog.name,
        "pins": dict(prog.pins),
        "code": [{"op": ins.op, "args": plain(ins.args)} for ins in prog.code],
        "labels": dict(prog.labels),
        "traps": plain(prog.traps),
        "holds": plain(prog.holds),
    }


def presets():
    """Each protocol's ready-made runs: the harts, their queues, and how
    long to run. Built with the test suites' own helpers, so the bytes are
    what the tests send."""
    import reference as ref
    import test_can
    import test_lin
    import test_onewire
    import test_ps2
    import test_swd
    import test_usb
    from janus import RESTART, STOP, WITNESS
    H = lambda role, tx=(), addr=None, fault=None, name=None: dict(  # noqa: E731
        role=role, tx=plain(list(tx)), addr=addr, fault=fault, name=name)
    swd_init = test_swd.INIT
    word = 0x12345678
    pid, other = ref.lin_pid(0x10), ref.lin_pid(0x23)
    lin_answer = test_lin.response([0x11, 0x22, 0x33, 0x44], pid)
    return {
        "UART": [
            dict(name="Send \"Janus\"", ticks=16 * 11 * 5 + 200,
                 harts=[H("A", b"Janus", name="sender"), H("B", name="receiver"), H(WITNESS)]),
            dict(name="A glitch in a stop bit", ticks=16 * 11 * 3 + 200,
                 harts=[H("A", b"Jan", fault=10, name="sender, one stop bit wrong"),
                        H("B", name="receiver"), H(WITNESS)]),
        ],
        "SPI": [
            dict(name="Four bytes each way", ticks=8 * 2 * 8 * 4 + 300,
                 harts=[H("C", [0x12, 0xA5, 0xFF, 0x00], name="controller"),
                        H("T", [0xDE, 0xAD, 0xBE, 0xEF], name="target"), H(WITNESS)]),
        ],
        "I2C": [
            dict(name="Write two bytes to 0x42", ticks=16 * 200,
                 harts=[H("C", [0x42 << 1, 0x11, 0x22], name="controller"),
                        H("T", addr=0x42, name="target at 0x42"), H(WITNESS)]),
            dict(name="Read a register (repeated start)", ticks=16 * 200,
                 harts=[H("C", [0x42 << 1, 0x07, RESTART, 0x42 << 1 | 1, 0xFF], name="controller"),
                        H("T", [0x5C], addr=0x42, name="target at 0x42"), H(WITNESS)]),
            dict(name="Nobody at 0x43: NACK, then STOP", ticks=16 * 60,
                 harts=[H("C", [0x43 << 1], name="controller"),
                        H("T", addr=0x42, name="target at 0x42"), H(WITNESS)]),
        ],
        "1-Wire": [
            dict(name="Reset, presence, Read ROM", ticks=1500 + test_onewire.SLOT * 80,
                 harts=[H("C", test_onewire.controller_queue(8), name="controller"),
                        H("T", test_onewire.ROM, name="device"), H(WITNESS)]),
        ],
        "CAN": [
            dict(name="One frame, ID 0x555", ticks=test_can.frame_ticks((0x555, [0xA5])) * 16 // 50 + 400,
                 harts=[H("S", test_can.queue(0x555, [0xA5]), name="node 1 sending"),
                        H("R", name="node 2"), H(WITNESS)]),
            dict(name="Two nodes contend: 0x120 wins, 0x321 drops out", ticks=test_can.frame_ticks(
                     (0x120, [0x11])) * 16 // 50 + 600,
                 harts=[H("S", test_can.queue(0x321, [0x22]), name="node 1, ID 0x321"),
                        H("S", test_can.queue(0x120, [0x11]), name="node 2, ID 0x120"), H(WITNESS)]),
        ],
        "USB": [
            dict(name="OUT transaction, 8 bytes", ticks=16 * 260,
                 harts=[H("A", test_usb.out_queue(test_usb.DATA), name="host"),
                        H("B", name="device"), H(WITNESS)]),
        ],
        "SWD": [
            dict(name="IDCODE, then a write and a read", ticks=8 * 2 * 420,
                 harts=[H("C", swd_init + test_swd.host_read(0, 0) + test_swd.host_write(1, 1, word)
                          + test_swd.host_read(1, 3), name="host (probe)"),
                        H("T", [test_swd.target_ack(1)] + test_swd.target_read(test_swd.IDCODE)
                          + [test_swd.target_ack(1)] * 2 + test_swd.target_read(0xCAFEF00D),
                          name="target (debug port)"), H(WITNESS)]),
            dict(name="No target answers", ticks=8 * 2 * 220,
                 harts=[H("C", swd_init + test_swd.host_read(0, 0), name="host (probe)"),
                        H(WITNESS)]),
        ],
        "LIN": [
            dict(name="A header, and the slave's 4-byte answer", ticks=16 * 110,
                 harts=[H("C", [pid], name="master"),
                        H("T", lin_answer + [STOP], addr=pid, name="slave for 0x10"), H(WITNESS)]),
            dict(name="Two slaves; a header nobody answers is flagged", ticks=16 * 230,
                 harts=[H("C", [pid, ref.lin_pid(0x08)], name="master"),
                        H("T", lin_answer + [STOP], addr=pid, name="slave for 0x10"),
                        H("T", test_lin.response([0x5A], other) + [STOP], addr=other,
                          name="slave for 0x23"), H(WITNESS)]),
        ],
        "PS/2": [
            dict(name="The keyboard sends two scan codes", ticks=3400,
                 harts=[H("A", name="host"), H("B", test_ps2.queued([0x1C, 0xF0]), name="keyboard"),
                        H(WITNESS)]),
            dict(name="The host sends a command", ticks=1800,
                 harts=[H("A", test_ps2.queued([0xED]), name="host"), H("B", name="keyboard"),
                        H(WITNESS)]),
            dict(name="Both at once: the host goes first", ticks=3400,
                 harts=[H("A", test_ps2.queued([0xED]), name="host"),
                        H("B", test_ps2.queued([0x1C]), name="keyboard"), H(WITNESS)]),
        ],
    }, (STOP, RESTART, ref)


def write_programs(path):
    out = []
    runs, _ = presets()
    for name, build, about in DEMO:
        prog = build()
        assert len(prog.code) <= 48
        out.append(dict(title=name, about=about, prog=export(prog), presets=runs[name],
                        role_dependent=prog.role_dependent_count()))
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("// Generated by demo/live/export_live.py from protocols.py. Do not edit.\n")
        f.write("window.JANUS_PROGRAMS = ")
        json.dump(out, f, separators=(",", ":"))
        f.write(";\n")
    print(f"{path}: {len(out)} programs")


class RecHart(Hart):
    live = []

    def __init__(self, prog, role, bus, addr=None, tx=(), fault=None):
        super().__init__(prog, role, bus, addr, tx, fault)
        self.rec = dict(prog=export(prog), role=role, addr=addr, fault=fault, tx=plain(list(tx)),
                        wire0=dict(bus.wire), ticks=[])
        self.q_after = list(self.tx_q)
        RecHart.live.append(self)

    def tick(self):
        row = {"w": dict(self.bus.wire)}
        if list(self.tx_q) != self.q_after:      # the test queued more since the last tick
            row["q"] = plain(list(self.tx_q))
        super().tick()
        row.update(o={k: v for k, v in self.out.items()}, v=self.violations, r=self.role,
                   a=self.arb_lost, n=len(self.rx_q), s=len(self.seen))
        self.q_after = list(self.tx_q)
        self.rec["ticks"].append(row)


def record(out_dir):
    import test_adversary
    import test_can
    import test_janus
    import test_lin
    import test_ps2
    import test_onewire
    import test_swd
    import test_usb
    modules = (test_janus, test_onewire, test_can, test_usb, test_adversary, test_swd, test_lin,
               test_ps2)
    for module in modules:
        module.Hart = RecHart
    test_usb.TRIALS, test_usb.RANDOM_PAYLOADS = 30, 5   # as the Verilog replay keeps it short
    test_adversary.RECOVERY = False
    test_adversary.STEP = 6
    cases = [(n, f, a) for n, f, a in test_janus.TESTS]
    for module in modules[1:]:
        cases += [(f.__name__, f, ()) for f in module.TESTS]
    os.makedirs(out_dir, exist_ok=True)
    count = ticks = 0
    with open(os.path.join(out_dir, "harts.jsonl"), "w", encoding="utf-8", newline="\n") as f:
        for name, fn, args in cases:
            RecHart.live = []
            with contextlib.redirect_stdout(io.StringIO()):
                fn(*args)
            for hart in RecHart.live:
                if not hart.rec["ticks"]:
                    continue
                rec = dict(hart.rec, case=name, rx=plain(list(hart.rx_q)), seen=plain(list(hart.seen)))
                f.write(json.dumps(rec, separators=(",", ":")) + "\n")
                count += 1
                ticks += len(hart.rec["ticks"])
    print(f"recorded {count} harts, {ticks} ticks, from {len(cases)} test cases")


def write_index(src, path):
    """page.html is written for a host that adds the document around it (an
    artifact viewer); index.html adds it, for a browser opening the file."""
    with open(src, encoding="utf-8") as f:
        page = f.read()
    nl = chr(10)
    head = nl.join(["<!doctype html>",
                    "<!-- Generated by demo/live/export_live.py from page.html. Do not edit. -->",
                    '<html lang="en">', "<head>", '<meta charset="utf-8">',
                    '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">'])
    page = page.replace("<style>", "<style>" + nl + "[hidden] { display: none !important }", 1)
    page = page.replace(nl + '<div class="wrap">', nl + "</head>" + nl + "<body>" + nl + '<div class="wrap">', 1)
    with open(path, "w", encoding="utf-8", newline=nl) as f:
        f.write(head + nl + page + "</body>" + nl + "</html>" + nl)
    print(f"{path}: from {src}")


if __name__ == "__main__":
    write_programs(os.path.join("demo", "live", "programs.js"))
    write_index(os.path.join("demo", "live", "page.html"), os.path.join("demo", "live", "index.html"))
    if len(sys.argv) == 3 and sys.argv[1] == "--replay":
        record(sys.argv[2])
    assert janus.WITNESS == "witness" and janus.ALL == "all"
