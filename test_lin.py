"""LIN cases, against independent reference devices (reference.py). See
KILL_TEST.md, "Hold-out test: LIN", for the rules.
Run: python test_lin.py [stress|mutants]"""
import contextlib
import io
import random
import sys
import traceback

import reference as ref
from janus import STOP, WITNESS, Bus, Hart, Ins
from protocols import C, T, lin

BIT = 25
CLOCK = 25_000_000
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


# --- What the host around a Janus hart queues and reads ------------------

def response(data, pid=None):
    """Data and its checksum: enhanced over the identifier when pid is given."""
    return list(data) + [ref.lin_checksum(data, pid)]


def frame_ticks(n):
    """A header and a response of n data bytes, and the 14 quiet bit times after."""
    return BIT * (14 + 10 + 10 + 10 * (n + 1) + 16)


def checked(frames, want):
    """The decoder's frames match want, a list of (pid, response), and every
    field is legal."""
    assert len(frames) == len(want), (len(frames), want)
    for f, (pid, resp) in zip(frames, want):
        assert f["break_bits"] >= 13 and f["delim_bits"] >= 1, f
        assert f["framing_errors"] == 0, f
        assert f["sync"] == ref.LIN_SYNC and f["pid"] == pid and f["parity_ok"], f
        assert f["response"] == resp, (f["response"], resp)


# --- Rules -----------------------------------------------------------------

@case
def test_kill_limits():
    prog = lin(BIT)
    print(f"     lin: {len(prog.code)} instructions, "
          f"{prog.role_dependent_count()} role-dependent")
    assert len(prog.code) <= 48
    assert prog.role_dependent_count() <= 3


@case
def test_every_role_shares_one_program():
    prog = lin(BIT)
    bus = Bus(prog.pins)
    harts = [Hart(prog, r, bus) for r in (C, T, WITNESS)]
    assert all(h.prog is prog for h in harts)


# --- Janus against Janus, read by the decoder ---------------------------------

@case
def test_lin_janus_master_slaves_witness_and_decoder():
    """Two slaves, each answering its own identifier, frames of 1, 2, 4 and 8
    bytes with classic and enhanced checksums."""
    prog = lin(BIT)
    bus = Bus(prog.pins)
    a, b = ref.lin_pid(0x10), ref.lin_pid(0x23)
    frames = [(a, [0x5A]), (b, [0x01, 0xFE]), (a, [0x00, 0xFF, 0x80, 0x7F]),
              (b, [0x55, 0xAA, 0x0F, 0xF0, 0x12, 0x34, 0x56, 0x78])]
    want = [(pid, response(d, pid if k % 2 else None)) for k, (pid, d) in enumerate(frames)]
    queued = {a: [], b: []}
    for pid, resp in want:
        queued[pid] += resp + [STOP]
    master = Hart(prog, C, bus, tx=[pid for pid, _ in frames])
    sa = Hart(prog, T, bus, addr=a, tx=queued[a])
    sb = Hart(prog, T, bus, addr=b, tx=queued[b])
    w = Hart(prog, WITNESS, bus)
    bus.add(master, sa, sb, w)
    bus.run(sum(frame_ticks(len(d)) for _, d in frames) + BIT * 20)
    checked(ref.decode_lin(bus.trace, BIT), want)
    assert list(master.rx_q) == [x for _, resp in want for x in resp], master.rx_q
    assert list(w.seen) == [x for pid, resp in want for x in [pid] + resp], w.seen
    assert not sa.tx_q and not sb.tx_q
    assert (master.violations, sa.violations, sb.violations, w.violations) == (0, 0, 0, 0)


# --- Against reference devices ------------------------------------------------

@case
def test_lin_janus_master_against_reference_slave():
    """The reference slave publishes one identifier and subscribes to the
    one the Janus master's own slave task publishes, on the same chip."""
    prog = lin(BIT)
    bus = Bus(prog.pins)
    mine, theirs = ref.lin_pid(0x05), ref.lin_pid(0x31)
    published = response([0xDE, 0xAD, 0xBE, 0xEF], theirs)
    sent = response([0x42, 0x24], mine)
    master = Hart(prog, C, bus, tx=[theirs, mine, theirs])
    task = Hart(prog, T, bus, addr=mine, tx=sent + [STOP])   # the master node's slave task
    slave = ref.LinSlave(bus, BIT, publish={theirs: published}, subscribe={mine: len(sent)})
    w = Hart(prog, WITNESS, bus)
    bus.add(master, task, slave, w)
    bus.run(frame_ticks(4) * 2 + frame_ticks(2) + BIT * 20)
    checked(ref.decode_lin(bus.trace, BIT), [(theirs, published), (mine, sent), (theirs, published)])
    assert slave.headers == [theirs, mine, theirs], slave.headers
    assert slave.got == [(mine, [(x, True) for x in sent])], slave.got
    assert list(master.rx_q) == published + sent + published, master.rx_q
    assert (master.violations, task.violations, w.violations) == (0, 0, 0)


@case
def test_lin_reference_master_against_janus_slave():
    """The Janus slave answers its identifier only, stores every header,
    and lets the frame another node publishes pass."""
    prog = lin(BIT)
    bus = Bus(prog.pins)
    mine, other = ref.lin_pid(0x1A), ref.lin_pid(0x2B)
    first, second = response([0x10, 0x20, 0x30]), response([0x99], mine)
    theirs = response([0x77, 0x66], other)
    master = ref.LinMaster(bus, [(mine, None), (other, theirs), (mine, None)], BIT)
    s = Hart(prog, T, bus, addr=mine, tx=first + [STOP] + second + [STOP])
    w = Hart(prog, WITNESS, bus)
    bus.add(master, s, w)
    bus.run(frame_ticks(3) * 3 + BIT * 40)
    checked(ref.decode_lin(bus.trace, BIT), [(mine, first), (other, theirs), (mine, second)])
    assert master.got == [[(x, True) for x in first], [], [(x, True) for x in second]], master.got
    # A slave stores the identifier of every header; of a frame not its own
    # it is a witness, and logs the response as a subscriber does.
    assert list(s.rx_q) == [mine, other, mine] and list(s.seen) == theirs, (s.rx_q, s.seen)
    assert (s.violations, w.violations) == (0, 0)


# --- Errors and recovery ------------------------------------------------------

@case
def test_lin_header_nobody_answers_is_flagged():
    prog = lin(BIT)
    bus = Bus(prog.pins)
    lonely, mine = ref.lin_pid(0x08), ref.lin_pid(0x09)
    data = response([0xC3, 0x3C], mine)
    master = Hart(prog, C, bus, tx=[lonely, mine])
    s = Hart(prog, T, bus, addr=mine, tx=data + [STOP])
    w = Hart(prog, WITNESS, bus)
    bus.add(master, s, w)
    bus.run(frame_ticks(0) + frame_ticks(2) + BIT * 20)
    checked(ref.decode_lin(bus.trace, BIT), [(lonely, []), (mine, data)])
    assert list(master.rx_q) == data, master.rx_q
    assert (master.violations, w.violations) == (1, 1), (master.violations, w.violations)
    assert s.violations == 1   # it was a witness of the frame nobody answered


@case
def test_lin_break_inside_a_response_starts_again():
    """A reference master cuts a response with a new break: every node starts
    again at the new header, and that frame, from another node, is clean."""
    prog = lin(BIT)
    bus = Bus(prog.pins)
    mine, other = ref.lin_pid(0x11), ref.lin_pid(0x22)
    # The fourth byte sends 1s under the break, which a slave that could
    # lose arbitration would lose to.
    long_answer = response([0x01, 0x02, 0x03, 0xFF, 0x05, 0x06, 0x07, 0x08], mine)
    theirs = response([0xAB, 0xCD], other)
    cut = BIT * 10 * 3 + BIT * 4   # three bytes and part of the fourth
    master = ref.LinMaster(bus, [("cut", mine, cut), (other, theirs)], BIT)
    s = Hart(prog, T, bus, addr=mine, tx=long_answer + [STOP])
    w = Hart(prog, WITNESS, bus)
    bus.add(master, s, w)
    bus.run(frame_ticks(8) + frame_ticks(2) + BIT * 20)
    frames = ref.decode_lin(bus.trace, BIT)
    assert len(frames) == 2 and frames[0]["response"][:3] == long_answer[:3], frames
    checked(frames[1:], [(other, theirs)])
    # The witness counts the cut byte, and both then read the next frame whole.
    assert w.violations == 1 and list(w.seen)[-3:] == theirs, (w.violations, w.seen)
    assert list(s.rx_q) == [mine, other] and list(s.seen)[-3:] == theirs, (s.rx_q, s.seen)
    # A break is known only after 11 bit times low, so under it the slave
    # finishes the fourth byte, which the break garbles on the wire, and
    # waits in its stop bit for the line to rise. The rest of that response
    # stays queued: the slave's host sees the frame was cut and decides what
    # to send next.
    assert list(s.tx_q) == long_answer[4:] + [STOP], s.tx_q


# --- Clock tolerance ----------------------------------------------------------

@case
def test_lin_reference_master_half_a_percent_off():
    for factor in (0.995, 1.005):
        prog = lin(BIT)
        bus = Bus(prog.pins)
        mine = ref.lin_pid(0x2C)
        data = response([0x00, 0xFF, 0x0F, 0xF0, 0x55, 0xAA, 0x01, 0x80], mine)
        master = ref.LinMaster(bus, [(mine, None)] * 2, BIT * factor)
        s = Hart(prog, T, bus, addr=mine, tx=(data + [STOP]) * 2)
        w = Hart(prog, WITNESS, bus)
        bus.add(master, s, w)
        bus.run(frame_ticks(8) * 2 + BIT * 40)
        assert master.got == [[(x, True) for x in data]] * 2, (factor, master.got)
        assert (s.violations, w.violations) == (0, 0), factor


@case
def test_lin_reference_slave_off_with_gaps():
    """A slave whose clock is 1.5% fast or slow, leaving 2 bit times before
    its response and between its bytes."""
    for factor in (0.985, 1.015):
        prog = lin(BIT)
        bus = Bus(prog.pins)
        theirs = ref.lin_pid(0x3A)
        data = response([0x5A, 0xA5, 0x00, 0xFF, 0x81, 0x18, 0x3C, 0xC3], theirs)
        master = Hart(prog, C, bus, tx=[theirs, theirs])
        slave = ref.LinSlave(bus, BIT * factor, publish={theirs: data}, gap_bits=2)
        w = Hart(prog, WITNESS, bus)
        bus.add(master, slave, w)
        bus.run((frame_ticks(8) + BIT * 20) * 2)
        assert list(master.rx_q) == data * 2, (factor, master.rx_q)
        assert (master.violations, w.violations) == (0, 0), factor


# --- Real bit rates -----------------------------------------------------------

def best_setting(rate):
    """The bit time in ticks (at most 127) and prescaler (at most 255) closest
    to rate at the chip's clock."""
    return min(((b, d) for b in range(8, 128) for d in range(256)),
               key=lambda s: abs(CLOCK / (s[0] * (s[1] + 1)) - rate))


@case
def test_lin_real_bit_rates_fit_the_clock():
    for rate in (19_200, 10_400, 9_600):
        bit, div = best_setting(rate)
        error = CLOCK / (bit * (div + 1)) / rate - 1
        print(f"     {rate} bit/s: bit {bit} ticks, div {div}, {error:+.3%}")
        assert abs(error) < 0.005
        prog = lin(bit, div)
        bus = Bus(prog.pins)
        pid = ref.lin_pid(0x01)
        data = response([0x12, 0x34], pid)
        master = Hart(prog, C, bus, tx=[pid])
        s = Hart(prog, T, bus, addr=pid, tx=data + [STOP])
        w = Hart(prog, WITNESS, bus)
        bus.add(master, s, w)
        bus.run(bit * 100)
        checked(ref.decode_lin(bus.trace, bit), [(pid, data)])
        assert list(master.rx_q) == data and w.violations == 0


@case
def test_lin_long_break():
    """A master may hold the break longer than 13 bit times."""
    prog = lin(BIT)
    bus = Bus(prog.pins)
    mine = ref.lin_pid(0x07)
    data = response([0x81, 0x42], mine)
    master = ref.LinMaster(bus, [(mine, None)] * 2, BIT, break_bits=20)
    s = Hart(prog, T, bus, addr=mine, tx=(data + [STOP]) * 2)
    w = Hart(prog, WITNESS, bus)
    bus.add(master, s, w)
    bus.run(frame_ticks(2) * 2 + BIT * 60)
    assert master.got == [[(x, True) for x in data]] * 2, master.got
    assert (s.violations, w.violations) == (0, 0)


# --- Stress: random frames at many bit times -------------------------------

def random_janus(bit, rng):
    """Four frames of 1 to 8 bytes between a Janus master, two slaves and a witness."""
    prog = lin(bit)
    bus = Bus(prog.pins)
    pids = [ref.lin_pid(i) for i in rng.sample(range(64), 2)]
    want = []
    for _ in range(4):
        pid = rng.choice(pids)
        data = [rng.randrange(256) for _ in range(rng.randint(1, 8))]
        want.append((pid, response(data, pid)))
    harts = [Hart(prog, C, bus, tx=[pid for pid, _ in want])]
    for pid in pids:
        harts.append(Hart(prog, T, bus, addr=pid,
                          tx=[x for p, r in want if p == pid for x in r + [STOP]]))
    harts.append(Hart(prog, WITNESS, bus))
    bus.add(*harts)
    bus.run(bit * 140 * len(want))
    frames = [(f.get("pid"), f.get("response")) for f in ref.decode_lin(bus.trace, bit)]
    ok = (frames == want and list(harts[0].rx_q) == [x for _, r in want for x in r]
          and not any(h.violations for h in harts))
    return None if ok else f"Janus nodes {want} {frames}"


def random_reference_master(bit, rng):
    """A reference master within 0.5%, with a break of 13 to 20 bit times."""
    prog = lin(bit)
    bus = Bus(prog.pins)
    pid = ref.lin_pid(rng.randrange(64))
    n = rng.randint(1, 8)
    answers = [response([rng.randrange(256) for _ in range(n)], pid) for _ in range(3)]
    master = ref.LinMaster(bus, [(pid, None)] * 3, bit * rng.uniform(0.995, 1.005),
                           break_bits=rng.choice([13, 14, 16, 20]))
    s = Hart(prog, T, bus, addr=pid, tx=[x for r in answers for x in r + [STOP]])
    w = Hart(prog, WITNESS, bus)
    bus.add(master, s, w)
    bus.run(bit * 230 * 3)
    ok = master.got == [[(x, True) for x in r] for r in answers] and not (s.violations or w.violations)
    return None if ok else f"reference master {answers} {master.got}"


def random_reference_slave(bit, rng):
    """A reference slave within 1.5%, with gaps of up to 3 bit times."""
    prog = lin(bit)
    bus = Bus(prog.pins)
    pid = ref.lin_pid(rng.randrange(64))
    data = response([rng.randrange(256) for _ in range(rng.randint(1, 8))])
    master = Hart(prog, C, bus, tx=[pid] * 3)
    slave = ref.LinSlave(bus, bit * rng.uniform(0.985, 1.015), publish={pid: data},
                         gap_bits=rng.choice([0, 0.5, 1, 2, 3]))
    w = Hart(prog, WITNESS, bus)
    bus.add(master, slave, w)
    bus.run(bit * 230 * 3)
    ok = list(master.rx_q) == data * 3 and not (master.violations or w.violations)
    return None if ok else f"reference slave {data} {list(master.rx_q)}"


def run_stress(per=30):
    """per runs of each kind at each bit time. Returns the number that failed."""
    bad = 0
    for bit in (8, 10, 12, 16, 25, 40, 64, 127):
        rng = random.Random(f"lin/{bit}")
        problems = [p for _ in range(per) for fn in (random_janus, random_reference_master,
                                                     random_reference_slave)
                    if (p := fn(bit, rng))]
        bad += len(problems)
        print(f"bit={bit:3} ticks: {3 * per - len(problems)}/{3 * per} clean", flush=True)
        if problems:
            print("    first:", problems[0][:150])
    return bad


# --- Bugs planted in the program --------------------------------------------

def run_mutants():
    """Plant one bug at a time in the program; some test must fail for each."""
    import protocols

    def nop():
        return Ins("mode", {"msb": False})   # writes the default: changes nothing

    def at(prog, op, **want):
        hits = [i for i, ins in enumerate(prog.code) if ins.op == op
                and all(k in ins.args and ins.args[k] == v for k, v in want.items())]
        assert hits, (op, want)
        return hits

    def replace(op, which=0, new=None, **want):
        def plant(prog):
            prog.code[at(prog, op, **want)[which]] = new() if new else nop()
        return plant

    def args(op, which=0, change=None, **want):
        def plant(prog):
            change(prog.code[at(prog, op, **want)[which]].args)
        return plant

    def hold(k, ticks):
        def plant(prog):
            pin, val, t, goto = prog.holds[k]
            prog.holds[k] = (pin, val, ticks(t), goto)
        return plant

    plants = {
        "every slave answers (no match)": replace("match"),
        "a slave never stops (no choice)": replace("choice"),
        "a slave loses its queue under a break (arbitration on)":
            args("mode", change=lambda a: a.update(lose_to="witness"), lose_to=None),
        "a missing response is not flagged": args("counter", change=lambda a: a.update(n=0), n=1),
        "the master does not store the response": args("store", 1, change=lambda a: a.update(party=T)),
        "the slave does not store the identifier": args("store", 0, change=lambda a: a.update(party=C)),
        "a break needs 13 bit times": hold(0, lambda t: t * 13 // 11),
        "the frame ends after 9 quiet bit times": hold(1, lambda t: t * 9 // 14),
        "the delimiter is checked": args("bits", 1, change=lambda a: a.update(free=False), src=1,
                                         free=True),
        "a short break (12 bit times)": args("bits", change=lambda a: a.update(dwell=a["dwell"] // 2),
                                             src=0, free=True),
        "sync byte one pair short": args("counter", change=lambda a: a.update(n=4), n=5),
    }
    real, survived = protocols.lin, 0
    for name, plant in plants.items():
        def bad(*a, plant=plant, **k):
            prog = real(*a, **k)
            plant(prog)
            return prog
        globals()["lin"] = bad
        failed = []
        for fn in TESTS:
            try:
                with contextlib.redirect_stdout(io.StringIO()):
                    fn()
            except Exception:
                failed.append(fn.__name__)
        globals()["lin"] = real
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
