"""SWD (ARM Serial Wire Debug) cases, against independent reference devices
(reference.py). See KILL_TEST.md for the rules. Run: python test_swd.py"""
import sys
import traceback

import reference as ref
from janus import WITNESS, Bus, Hart
from protocols import C, T, swd

HALF = 6
IDCODE = 0x2BA01477
INIT = ref.SWD_LINE_RESET + ref.SWD_JTAG_TO_SWD + ref.SWD_LINE_RESET + [0x00]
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


# --- What the software around a Janus hart queues and reads -------------

def host_read(apndp, addr):
    return [ref.swd_request(apndp, 1, addr)]


def host_write(apndp, addr, value):
    return ([ref.swd_request(apndp, 0, addr)] + [value >> 8 * i & 0xFF for i in range(4)]
            + [ref.swd_parity(value)])


def target_ack(ack):
    """Bits 0 and 4 are the turnarounds around it: 1 lets the line go."""
    return 1 | ack << 1 | 1 << 4


def target_read(value):
    """The data, then the parity bit, with bit 1 the turnaround after it."""
    return [value >> 8 * i & 0xFF for i in range(4)] + [ref.swd_parity(value) | 2]


def parse_host(rx, reads):
    """A Janus host's receive queue as (ack, value, parity_ok) per
    transaction, as the reference host reports them. reads: True for each
    transaction that was a read."""
    rx, out = list(rx), []
    for is_read in reads:
        ack = rx.pop(0) >> 5
        if ack == ref.SWD_OK and is_read:
            value = sum(b << 8 * i for i, b in enumerate(rx[:4]))
            out.append((ack, value, rx[4] >> 7 == ref.swd_parity(value)))
            del rx[:5]
        else:
            out.append((ack, None, None))
    assert not rx, rx
    return out


def target_word(rx):
    """The word and parity bit a Janus target received in a write."""
    value = sum(b << 8 * i for i, b in enumerate(rx[:4]))
    return value, rx[4] >> 7


def run(*agents):
    bus = agents[0].bus
    bus.add(*agents)
    bus.run(HALF * 2 * 1200)
    return bus


# --- Rules ---------------------------------------------------------------

@case
def test_kill_limits():
    prog = swd(HALF)
    print(f"     swd: {len(prog.code)} instructions, "
          f"{prog.role_dependent_count()} role-dependent")
    assert len(prog.code) <= 48
    assert prog.role_dependent_count() <= 3


@case
def test_every_role_shares_one_program():
    prog = swd(HALF)
    bus = Bus(prog.pins)
    harts = [Hart(prog, r, bus) for r in (C, T, WITNESS)]
    assert all(h.prog is prog for h in harts)


# --- Janus against Janus, read by the decoder -----------------------------

@case
def test_swd_janus_pair_witness_and_decoder():
    prog = swd(HALF)
    bus = Bus(prog.pins)
    word = 0x12345678
    c = Hart(prog, C, bus, tx=INIT + host_read(0, 0) + host_write(1, 1, word) + host_read(1, 3))
    t = Hart(prog, T, bus, tx=[target_ack(1)] + target_read(IDCODE) + [target_ack(1)] * 2
             + target_read(0xCAFEF00D))
    w = Hart(prog, WITNESS, bus)
    run(c, t, w)
    host, tgt = list(c.rx_q), list(t.rx_q)
    assert parse_host(host, [True, False, True]) == [
        (1, IDCODE, True), (1, None, None), (1, 0xCAFEF00D, True)], host
    assert target_word(tgt) == (word, ref.swd_parity(word)), tgt
    # The witness logs every byte in wire order: the read, the write's
    # acknowledgement and data, then the second read.
    assert list(w.seen) == host[:7] + tgt + host[7:], list(w.seen)
    assert ref.decode_swd(bus.trace) == [
        dict(apndp=0, rnw=1, addr=0, ack=1, data=IDCODE, parity_ok=True),
        dict(apndp=1, rnw=0, addr=1, ack=1, data=word, parity_ok=True),
        dict(apndp=1, rnw=1, addr=3, ack=1, data=0xCAFEF00D, parity_ok=True)]
    assert (c.violations, t.violations, w.violations) == (0, 0, 0)
    assert (c.role, t.role) == (C, T)


# --- Janus against the reference devices ----------------------------------

@case
def test_swd_janus_host_against_reference_target():
    """A debug session's opening: IDCODE, power-up through CTRL/STAT, then an
    AP write and the posted AP read, with RDBUFF behind it."""
    prog = swd(HALF)
    bus = Bus(prog.pins)
    tx = INIT + host_read(0, 0) + host_write(0, 1, 0x50000000) + host_read(0, 1)
    tx += host_write(0, 2, 0x00000010)          # SELECT: AP bank 1
    tx += host_write(1, 2, 0xA5A5F00F)          # AP register 2 of bank 1
    tx += host_read(1, 2) + host_read(0, 3)     # posted: the AP read gives 0, RDBUFF the value
    c = Hart(prog, C, bus, tx=tx)
    t = ref.SwdTarget(bus, IDCODE)
    w = Hart(prog, WITNESS, bus)
    run(c, t, w)
    got = parse_host(c.rx_q, [True, False, True, False, False, True, True])
    assert got == [(1, IDCODE, True), (1, None, None), (1, 0xF0000000, True),
                   (1, None, None), (1, None, None), (1, 0, True), (1, 0xA5A5F00F, True)], got
    assert t.ctrl == 0xF0000000 and t.select == 0x10 and t.ap[(1, 2)] == 0xA5A5F00F
    assert (c.violations, w.violations) == (0, 0)


@case
def test_swd_janus_target_against_reference_host():
    prog = swd(HALF)
    bus = Bus(prog.pins)
    script = [("raw", INIT), ("read", 0, 0), ("write", 1, 1, 0x0BADBEEF), ("read", 1, 3)]
    h = ref.SwdHost(bus, script, HALF)
    t = Hart(prog, T, bus, tx=[target_ack(1)] + target_read(IDCODE) + [target_ack(1)] * 2
             + target_read(0x13579BDF))
    run(h, t)
    assert h.results == [(1, IDCODE, True), (1, 0x0BADBEEF, True), (1, 0x13579BDF, True)], h.results
    assert target_word(list(t.rx_q)) == (0x0BADBEEF, ref.swd_parity(0x0BADBEEF))
    assert t.violations == 0


@case
def test_swd_wait_fault_and_retry():
    """WAIT and FAULT end the transaction after the acknowledgement and a
    turnaround; the host retries, and neither counts a violation."""
    prog = swd(HALF)
    bus = Bus(prog.pins)
    tx = INIT + host_read(0, 0) * 3 + host_write(0, 0, 1 << 2) + host_read(0, 0)
    c = Hart(prog, C, bus, tx=tx)
    t = ref.SwdTarget(bus, IDCODE, acks=[ref.SWD_WAIT, ref.SWD_FAULT])
    w = Hart(prog, WITNESS, bus)
    run(c, t, w)
    got = parse_host(c.rx_q, [True, True, True, False, True])
    assert got == [(2, None, None), (4, None, None), (1, IDCODE, True), (1, None, None),
                   (1, IDCODE, True)], got
    assert (c.violations, w.violations) == (0, 0)


@case
def test_swd_no_answer_counts_a_violation_and_line_reset_recovers():
    """A request with a bad parity bit gets no answer: the pull-up reads
    0b111, and every Janus hart counts a violation. The target waits for a
    line reset, after which the session goes on."""
    prog = swd(HALF)
    bus = Bus(prog.pins)
    bad = ref.swd_request(0, 1, 0) ^ 1 << 5
    c = Hart(prog, C, bus, tx=INIT + [bad] + INIT + host_read(0, 0))
    t = ref.SwdTarget(bus, IDCODE)
    w = Hart(prog, WITNESS, bus)
    run(c, t, w)
    assert parse_host(c.rx_q, [True, True]) == [(7, None, None), (1, IDCODE, True)], list(c.rx_q)
    assert (c.violations, w.violations) == (1, 1)


@case
def test_swd_write_parity_error_reaches_the_target():
    """The Janus host sends what its queue holds: a wrong data parity bit
    makes the reference target drop the write and set WDATAERR."""
    prog = swd(HALF)
    bus = Bus(prog.pins)
    write = host_write(0, 2, 0x20)
    write[-1] ^= 1
    c = Hart(prog, C, bus, tx=INIT + write + host_read(0, 1))
    t = ref.SwdTarget(bus, IDCODE)
    run(c, t)
    assert t.select == 0 and t.ctrl & 1 << 7, (t.select, hex(t.ctrl))
    assert parse_host(c.rx_q, [False, True]) == [(1, None, None), (1, 1 << 7, True)]


if __name__ == "__main__":
    sys.exit(main())
