"""Record harts running random programs against random wires, for replay on the RTL.

The test replay (gen_vectors.py) checks the Verilog against the model on the
programs someone wrote. This checks it on programs nobody wrote: random
well-formed instruction sequences, random mode values, random traps, any role,
on 1 to 4 pins, against wires that a random driver moves at random times.
The files are in the same format, so tb_replay.v replays them unchanged.

Run from the project root: python3 rtl/fuzz_vectors.py <output-dir> <count> [seed]
"""
import contextlib
import io
import os
import random
import sys

sys.path.insert(0, os.getcwd())
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from gen_vectors import RecHart, write_hart  # noqa: E402
from janus import (ALL, INIT1, ONES, OPEN_DRAIN, PUSH_PULL, RESTART, STOP,  # noqa: E402
                   WITNESS, Bus, Prog)

A, B = "A", "B"
PARTIES = [A, B, ALL, WITNESS]
TICKS = 3000
LONG = 70000
# The model leaves the clock pin, clock owner and stuffing error target unset
# until a program writes them (the hart resets them to pin 0, party 0 and
# address 0). Each program writes them in its first 4 ticks, so no trap may
# fire before then: the wires stay still and hold traps wait this long.
SETUP = 12


class Noise:
    """Another party on the bus: it holds each pin released, low or high for a
    random time. Its pace is set per run, from glitches to slow levels."""

    def __init__(self, rng, pins):
        self.rng, self.out = rng, {}
        self.pace = {p: rng.choice([1, 2, 4, 8, 20, 60, 300]) for p in pins}
        self.left = {p: 0 for p in pins}
        self.quiet = rng.random() < 0.15   # sometimes nothing else drives at all
        self.wait = SETUP

    def tick(self):
        self.wait -= 1
        if self.quiet or self.wait > 0:
            return
        for pin, pace in self.pace.items():
            self.left[pin] -= 1
            if self.left[pin] <= 0:
                self.left[pin] = self.rng.randint(1, 2 * pace)
                self.out[pin] = self.rng.choice([None, None, 0, 1])


def dwell(rng):
    return rng.choice([rng.randint(1, 8), rng.randint(4, 24), rng.randint(16, 80)])


def mode_field(rng, pins, labels):
    name = rng.choice(["msb", "resync", "stuff", "poly", "width", "on_error", "lose_to",
                       "clk", "clk_owner", "cpol", "cpha", "lane2", "div", "pair",
                       "nrzi", "resid", "on_break", "xor"])
    value = {
        "msb": lambda: rng.random() < 0.5,
        "resync": lambda: rng.choice(pins),
        "stuff": lambda: rng.choice([0, rng.randint(1, 15), rng.randint(1, 15) | ONES]),
        "poly": lambda: rng.randrange(1 << 16),
        "width": lambda: rng.randint(1, 16) | rng.choice([0, INIT1]),
        "on_error": lambda: rng.choice(labels),
        "lose_to": lambda: rng.choice([A, B, WITNESS, None]),
        "clk": lambda: rng.choice(pins),
        "clk_owner": lambda: rng.choice(PARTIES),
        "cpol": lambda: rng.randint(0, 1),
        "cpha": lambda: rng.randint(0, 1),
        "lane2": lambda: (rng.choice(pins), rng.choice(PARTIES)),
        "div": lambda: rng.choice([0, 0, 0, 1, 2, 3]),
        "pair": lambda: rng.choice([pins[-1], None]) if len(pins) > 1 else None,
        "nrzi": lambda: rng.random() < 0.5,
        "resid": lambda: rng.randrange(1 << 16),
        "on_break": lambda: rng.choice(labels + [None]),
        "xor": lambda: rng.randrange(1 << 16),
    }[name]()
    return name, value


def instruction(rng, p, pins, labels):
    op = rng.choices(["set", "bits", "claim", "load", "store", "branch", "choice",
                      "match", "counter", "mode"],
                     weights=[6, 30, 4, 8, 8, 10, 3, 2, 5, 14])[0]
    pin, party = rng.choice(pins), rng.choice(PARTIES)
    if op == "set":
        p.set(pin, party, rng.choice([0, 1, None]))
    elif op == "bits":
        n = rng.choice([1, 1, 2, 3, 8, rng.randint(1, 16)])
        if rng.random() < 0.3:
            stream = rng.random() < 0.4
            p.bits(pin, party, n=n, dwell=dwell(rng), clocked=True, stream=stream,
                   keep=stream and rng.random() < 0.5)
        else:
            # A timed bit is never sent on its own pair pin, which is the
            # last pin: the pair would overwrite the bit itself.
            pin = rng.choice(pins[:-1] or pins)
            if rng.random() < 0.08:
                p.bits(pin, party, n=n, src=0, dwell=dwell(rng), brk=True,
                       sync=rng.random() < 0.3, free=rng.random() < 0.3)
            else:
                src = rng.choice(["tx", "tx", "crc", 0, 1])
                p.bits(pin, party, n=n, src=src, dwell=dwell(rng),
                       sync=src in (0, 1) and rng.random() < 0.4, free=rng.random() < 0.2)
    elif op == "claim":
        p.claim(rng.choice([A, B]), pin,
                otherwise=rng.choice([None, A, B, WITNESS]))
    elif op == "load":
        if rng.random() < 0.3:
            p.load(party, imm=rng.randrange(256))
        else:
            p.load(party, keep=rng.random() < 0.4)
    elif op == "store":
        p.store(party, lane=rng.randint(0, 1))
    elif op == "branch":
        p.branch(rng.choice(["always", "last0", "last1", "count0", "loop", "crc_bad"]),
                 rng.choice(labels))
    elif op == "choice":
        on = tuple(x for x in (None, STOP, RESTART) if rng.random() < 0.5) or (None,)
        p.choice(party, on, rng.choice(labels))
    elif op == "match":
        p.match(party, shift=rng.randrange(8))
    elif op == "counter":
        if rng.random() < 0.6:
            p.counter(rng.randrange(256))
        else:
            p.counter(mask=rng.randrange(256), cap=rng.randrange(256))
    else:
        p.mode(**dict([mode_field(rng, pins, labels)]))


def program(rng, name):
    """A random program. Its set-up gives every setting a defined value before
    the body can use it: a CRC width of 1 to 16 (the width is undefined
    outside that range, see KILL_TEST.md), a stuffing error target and a
    clock pin and owner. The body may change any of them again. It ends in a
    jump, so the hart never runs past it."""
    pins = [f"P{i}" for i in range(rng.randint(1, 4))]
    p = Prog(name, {pin: rng.choice([OPEN_DRAIN, PUSH_PULL]) for pin in pins})
    length = rng.randint(6, 40)
    labels = [f"L{i}" for i in range(length)]
    p.mode(width=rng.randint(1, 16) | rng.choice([0, INIT1]))
    p.mode(on_error=rng.choice(labels), clk=rng.choice(pins),
           clk_owner=rng.choice(PARTIES))
    while len(p.code) < length - 1:
        instruction(rng, p, pins, labels)
    del p.code[length - 1:]
    p.jump(rng.choice(labels))   # memory past the program is not loaded
    p.labels = {label: i for i, label in enumerate(labels)}
    for _ in range(rng.choice([0, 0, 1, 2])):
        level = (rng.choice(pins), rng.randint(0, 1)) if rng.random() < 0.4 else None
        p.trap((rng.choice(pins), rng.randint(0, 1)), rng.choice(labels), level)
    for _ in range(rng.choice([0, 0, 1, 2])):
        p.hold_trap(rng.choice(pins), rng.randint(0, 1),
                    rng.choice([rng.randint(SETUP, 20), rng.randint(20, 200)]),
                    rng.choice(labels))
    return p


def queue(rng):
    items = []
    for _ in range(rng.choice([0, 1, 3, 8, 16])):
        r = rng.random()
        items.append(STOP if r < 0.06 else RESTART if r < 0.12 else rng.randrange(256))
    return items


def run(rng, name):
    p = program(rng, name)
    bus = Bus(p.pins, pull=rng.randint(0, 1))
    RecHart.live = []
    hart = RecHart(p, rng.choice([A, A, B, B, WITNESS]), bus, addr=rng.randrange(256),
                   tx=queue(rng),
                   fault=rng.randrange(64) if rng.random() < 0.1 else None)
    noise = Noise(rng, list(p.pins))
    # Who comes first wins a push-pull pin both drive, so sometimes the hart
    # reads a level other than the one it drives.
    bus.add(*((noise, hart) if rng.random() < 0.3 else (hart, noise)))
    hart.cut = None
    with contextlib.redirect_stdout(io.StringIO()):
        try:
            # One run in a hundred is long enough for a hold trap's count to
            # reach its top, 65535 ticks.
            ticks = LONG if rng.random() < 0.01 else rng.choice([TICKS // 3, TICKS])
            # The host adds to the queue during the run, after the hart may
            # have emptied or cleared it. This has its own stream, so the
            # program, queue and wires are the ones drawn without it.
            more = random.Random(f"{name}/refill")
            done = 0
            for at in sorted(more.randrange(1, ticks) for _ in range(more.choice([0, 0, 1, 2, 4]))):
                bus.run(at - done)
                done = at
                hart.tx_q.extend(queue(more) or [more.randrange(256)])
            bus.run(ticks - done)
        except TypeError as e:
            # The program loaded a STOP or RESTART entry as data, which the
            # model leaves undefined (programs take them with `choice`).
            if "Token" not in str(e):
                raise
            hart.cut = len(hart.rows)
    return hart


def main():
    out, count = sys.argv[1], int(sys.argv[2])
    seed = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    os.makedirs(out, exist_ok=True)
    for i in range(count):
        # Each program has its own stream, so any one can be rebuilt alone.
        # A program that broke the rules is replaced by a fresh draw.
        stream = f"{seed}/{i}"
        hart = run(random.Random(stream), f"fuzz{seed}_{i}")
        while hart.cut is not None:
            stream += "+"
            hart = run(random.Random(stream), f"fuzz{seed}_{i}")
        write_hart(hart, os.path.join(out, f"{i:05d}"))
        print(f"{i:05d} {hart.prog.name} {hart.rec_role} stream={stream} {len(hart.rows)}")


if __name__ == "__main__":
    main()
