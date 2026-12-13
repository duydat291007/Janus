"""PS/2 cases, against independent reference devices (reference.py). See
KILL_TEST.md, "Hold-out test: PS/2", for the rules. One tick is 1 us.
Run: python test_ps2.py [stress|mutants]"""
import contextlib
import io
import random
import sys
import traceback

import reference as ref
from janus import WITNESS, Bus, Hart, Ins
from protocols import D, H, ps2

TESTS = []


def case(fn):
    TESTS.append(fn)
    return fn


def main():
    failed = 0
    for fn in TESTS:
        try:
            fn()
            print(f"PASS {fn.__name__}")
        except Exception:
            failed += 1
            print(f"FAIL {fn.__name__}")
            print(traceback.format_exc(limit=-2))
    print(f"\n{len(TESTS) - failed}/{len(TESTS)} passed")
    return 1 if failed else 0


# --- What the host software around a Janus hart queues and reads ---------

def queued(data):
    """Each byte, then its odd parity bit, as a sender's queue holds them."""
    return [x for b in data for x in (b, ref.ps2_parity(b))]


def received(rx):
    """A receiver's queue as (byte, parity right) pairs: the byte, then an
    entry whose bit 7 is the parity bit it read."""
    rx = list(rx)
    assert len(rx) % 2 == 0, rx
    return [(rx[i], rx[i + 1] >> 7 == ref.ps2_parity(rx[i])) for i in range(0, len(rx), 2)]


def frame_ticks(n):
    return 1400 * n + 600


def timing_ok(frames):
    for f in frames:
        halves = f["halves"]
        assert halves and min(halves) >= 30 and max(halves) <= 50, (f["dir"], sorted(set(halves)))
        if f["dir"] == "h2d":
            assert f["inhibit"] >= ref.PS2_INHIBIT, f["inhibit"]


def janus(host_tx=(), device_tx=(), half=36, div=0):
    prog = ps2(half, div)
    bus = Bus(prog.pins)
    h = Hart(prog, H, bus, tx=queued(host_tx))
    d = Hart(prog, D, bus, tx=queued(device_tx))
    w = Hart(prog, WITNESS, bus)
    bus.add(h, d, w)
    return bus, h, d, w


# --- Rules -----------------------------------------------------------------

@case
def test_kill_limits():
    prog = ps2()
    print(f"     ps2: {len(prog.code)} instructions, "
          f"{prog.role_dependent_count()} role-dependent")
    assert len(prog.code) <= 48
    assert prog.role_dependent_count() <= 3


@case
def test_every_role_shares_one_program():
    prog = ps2()
    bus = Bus(prog.pins)
    harts = [Hart(prog, r, bus) for r in (H, D, WITNESS)]
    assert all(h.prog is prog for h in harts)


# --- Janus against Janus, read by the decoder --------------------------------

SCAN = [0x1C, 0x00, 0xFF, 0x55, 0xAA, 0xF0, 0x1C, 0x80]


@case
def test_ps2_janus_device_to_host_witness_and_decoder():
    bus, h, d, w = janus(device_tx=SCAN)
    bus.run(frame_ticks(len(SCAN)))
    frames = ref.decode_ps2(bus.trace)
    assert [(f["dir"], f["byte"]) for f in frames] == [("d2h", b) for b in SCAN], frames
    assert all(f["start"] == 0 and f["stop"] == 1 and f["parity_ok"] for f in frames)
    timing_ok(frames)
    assert received(h.rx_q) == [(b, True) for b in SCAN], h.rx_q
    assert list(w.seen) == list(h.rx_q), (w.seen, h.rx_q)
    assert (h.violations, d.violations, w.violations) == (0, 0, 0)


@case
def test_ps2_janus_host_to_device_witness_and_decoder():
    cmds = [0xED, 0x02, 0xFF, 0x00, 0xF3, 0x20]
    bus, h, d, w = janus(host_tx=cmds)
    bus.run(frame_ticks(len(cmds)))
    frames = ref.decode_ps2(bus.trace)
    assert [(f["dir"], f["byte"]) for f in frames] == [("h2d", b) for b in cmds], frames
    assert all(f["parity_ok"] and f["stop"] == 1 and f["ack"] for f in frames)
    timing_ok(frames)
    assert received(d.rx_q) == [(b, True) for b in cmds], d.rx_q
    assert list(w.seen) == list(d.rx_q)
    assert (h.violations, d.violations, w.violations) == (0, 0, 0)


# --- Against reference devices ------------------------------------------------

@case
def test_ps2_janus_host_against_reference_keyboard():
    """The host resets a keyboard and sets its LEDs; the keyboard answers each
    command with 0xFA, the reset also with 0xAA, and sends two scan codes."""
    prog = ps2()
    bus = Bus(prog.pins)
    h = Hart(prog, H, bus, tx=queued([0xFF, 0xED, 0x02]))
    kb = ref.Ps2Device(bus, half=40, send=[0x1C, 0xF0])
    w = Hart(prog, WITNESS, bus)
    bus.add(h, kb, w)
    bus.run(frame_ticks(10))
    assert kb.got == [(0xFF, True), (0xED, True), (0x02, True)], kb.got
    got = [b for b, ok in received(h.rx_q) if ok]
    assert sorted(got) == sorted([0x1C, 0xF0, 0xFA, 0xAA, 0xFA, 0xFA]), [hex(b) for b in got]
    assert len(got) == len(received(h.rx_q))
    assert got.index(0xAA) == got.index(0xFA) + 1   # the reset's two answers in order
    assert (h.violations, w.violations) == (0, 0)


@case
def test_ps2_janus_device_against_reference_host():
    prog = ps2()
    bus = Bus(prog.pins)
    host = ref.Ps2Host(bus, send=[0xED, 0x07, 0xF4])
    d = Hart(prog, D, bus, tx=queued([0x1C, 0x32, 0xF0, 0x1C]))
    w = Hart(prog, WITNESS, bus)
    bus.add(host, d, w)
    bus.run(frame_ticks(8))
    assert received(d.rx_q) == [(0xED, True), (0x07, True), (0xF4, True)], d.rx_q
    assert host.acks == [True, True, True], host.acks
    assert [b for b, ok in host.got if ok] == [0x1C, 0x32, 0xF0, 0x1C], host.got
    assert len(host.got) == 4
    assert (d.violations, w.violations) == (0, 0)


# --- Both at once, and errors ---------------------------------------------------

@case
def test_ps2_both_at_once_the_host_wins():
    bus, h, d, w = janus(host_tx=[0xED], device_tx=[0x1C])
    bus.run(frame_ticks(3))
    frames = ref.decode_ps2(bus.trace)
    assert [(f["dir"], f["byte"]) for f in frames] == [("h2d", 0xED), ("d2h", 0x1C)], frames
    assert received(d.rx_q) == [(0xED, True)] and received(h.rx_q) == [(0x1C, True)]
    assert (h.violations, d.violations, w.violations) == (0, 0, 0)


@case
def test_ps2_reference_keyboard_at_10_and_16_7_khz():
    for half in (50, 30):
        prog = ps2()
        bus = Bus(prog.pins)
        h = Hart(prog, H, bus)
        kb = ref.Ps2Device(bus, half=half, send=SCAN)
        w = Hart(prog, WITNESS, bus)
        bus.add(h, kb, w)
        bus.run(frame_ticks(len(SCAN)) * 2)
        assert received(h.rx_q) == [(b, True) for b in SCAN], (half, h.rx_q)
        assert (h.violations, w.violations) == (0, 0), half


@case
def test_ps2_missing_ack_is_flagged():
    prog = ps2()
    bus = Bus(prog.pins)
    h = Hart(prog, H, bus, tx=queued([0xED, 0x02]))
    kb = ref.Ps2Device(bus, half=40, answer=False, ack=False)
    w = Hart(prog, WITNESS, bus)
    bus.add(h, kb, w)
    bus.run(frame_ticks(4))
    assert [b for b, _ in kb.got] == [0xED, 0x02], kb.got
    assert (h.violations, w.violations) == (2, 2), (h.violations, w.violations)


@case
def test_ps2_one_microsecond_ticks_at_25_mhz():
    div = 24
    assert 25_000_000 / (div + 1) == 1_000_000
    bus, h, d, w = janus(host_tx=[0xF4], device_tx=[0xFA], div=div)
    bus.run(frame_ticks(3))
    assert received(d.rx_q) == [(0xF4, True)] and received(h.rx_q) == [(0xFA, True)]
    assert (h.violations, d.violations, w.violations) == (0, 0, 0)


# --- Stress: random traffic -------------------------------------------------

def random_run(rng):
    """One random run. Returns a description of what went wrong, or None."""
    kind = rng.randrange(4)
    up = [rng.randrange(256) for _ in range(rng.randint(1, 5))]
    down = [rng.randrange(256) for _ in range(rng.randint(1, 4))]
    if kind == 0:   # Janus nodes, both ways at once
        bus, h, d, w = janus(host_tx=down, device_tx=up)
        bus.run(frame_ticks(len(up) + len(down)) + 2000)
        ok = (received(h.rx_q) == [(b, True) for b in up]
              and received(d.rx_q) == [(b, True) for b in down]
              and not (h.violations or d.violations or w.violations))
        return None if ok else f"Janus nodes {up} {down} {list(h.rx_q)} {list(d.rx_q)}"
    prog = ps2()
    bus = Bus(prog.pins)
    w = Hart(prog, WITNESS, bus)
    if kind in (1, 2):   # a Janus host against a keyboard at any clock rate
        h = Hart(prog, H, bus, tx=queued(down) if kind == 2 else [])
        kb = ref.Ps2Device(bus, half=rng.uniform(30, 50), send=up, answer=False)
        bus.add(h, kb, w)
        bus.run(frame_ticks(len(up) + len(down)) * 2 + 3000)
        want_kb = [(b, True) for b in down] if kind == 2 else []
        ok = (sorted(received(h.rx_q)) == sorted((b, True) for b in up) and kb.got == want_kb
              and not (h.violations or w.violations))
        return None if ok else f"host vs keyboard {up} {down} {list(h.rx_q)} {kb.got}"
    d = Hart(prog, D, bus, tx=queued(up))   # a Janus device against a reference host
    host = ref.Ps2Host(bus, send=down, gap=rng.randint(60, 600))
    bus.add(host, d, w)
    bus.run(frame_ticks(len(up) + len(down)) * 2 + 3000)
    ok = (received(d.rx_q) == [(b, True) for b in down] and host.acks == [True] * len(down)
          and sorted(host.got) == sorted((b, True) for b in up)
          and not (d.violations or w.violations))
    return None if ok else f"device vs host {up} {down} {list(d.rx_q)} {host.got} {host.acks}"


def run_stress(n=200):
    rng = random.Random("ps2")
    problems = [p for p in (random_run(rng) for _ in range(n)) if p]
    print(f"stress: {n - len(problems)}/{n} clean")
    for p in problems[:3]:
        print("    ", p[:160])
    return len(problems)


# --- Bugs planted in the program --------------------------------------------

def run_mutants():
    """Plant one bug at a time in the program; some test must fail for each."""
    def nop():
        return Ins("mode", {"msb": False})   # writes the default: changes nothing

    def at(prog, op, **want):
        hits = [i for i, ins in enumerate(prog.code) if ins.op == op
                and all(k in ins.args and ins.args[k] == v for k, v in want.items())]
        assert hits, (op, want)
        return hits

    def replace(op, which=0, **want):
        def plant(prog):
            prog.code[at(prog, op, **want)[which]] = nop()
        return plant

    def args(op, which=0, change=None, **want):
        def plant(prog):
            change(prog.code[at(prog, op, **want)[which]].args)
        return plant

    def hold(ticks):
        def plant(prog):
            pin, val, _, goto = prog.holds[0]
            prog.holds[0] = (pin, val, ticks, goto)
        return plant

    plants = {
        "the host never asks to send (no host choice)": replace("choice", 0),
        "the device sends from an empty queue (no device choice)": replace("choice", 1),
        "the device ignores a held clock": replace("branch", 0, cond="last0"),
        "the device's frame read as the clock rises": args("mode", 0, change=lambda a: a.update(cpha=1), cpha=0),
        "the host's frame read as the clock falls": args("mode", 0, change=lambda a: a.update(cpha=0), cpha=1),
        "a request seen after 40 us": hold(40),
        "a request seen only after 300 us": hold(300),
        "no wait after the ACK": args("bits", change=lambda a: a.update(dwell=1), dwell=64),
        "a missing ACK not counted": replace("branch", 0, cond="crc_bad"),
        "the device's byte stored by the device": args("store", 0, change=lambda a: a.update(party=D)),
        "the host's byte stored by the host": args("store", 2, change=lambda a: a.update(party=H)),
        "the ACK sent by the host": args("bits", change=lambda a: a.update(owner=H), clocked=True, n=1,
                                         owner=D, which=3),
    }
    real, survived = ps2, 0
    for name, plant in plants.items():
        def bad(*a, plant=plant, **k):
            prog = real(*a, **k)
            plant(prog)
            return prog
        globals()["ps2"] = bad
        failed = []
        for fn in TESTS:
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    fn()
            except Exception:
                failed.append(fn.__name__)
        globals()["ps2"] = real
        survived += not failed
        print(f"{'CAUGHT' if failed else 'SURVIVED':8} {name}: {len(failed)} failed {failed[:2]}",
              flush=True)
    return survived


if __name__ == "__main__":
    if sys.argv[1:] == ["stress"]:
        sys.exit(1 if run_stress() else 0)
    if sys.argv[1:] == ["mutants"]:
        sys.exit(1 if run_mutants() else 0)
    sys.exit(main())
