"""Tick-level behavioural model of the consolidated Janus choreography ISA.

A program describes a whole protocol. Each hart runs the same program with a
role; a bit owned by another party becomes a wait, a sample, or a check.
There is deliberately no "if role == X" instruction.

There is one bit engine. A bit is timed either by the hart's timebase or by a
clock pin, and passes through one shifter, one stuffer and one CRC.
"""
from collections import deque
from dataclasses import dataclass, field

WITNESS = "witness"
ALL = "all"  # every participant except a witness
OPEN_DRAIN, PUSH_PULL = True, False
SYNC_LAG = 2  # ticks from a hart driving a pin to any hart seeing it change
ONES = 16   # mode(stuff=n | ONES): stuff a 0 after n ones; zeros are never stuffed
INIT1 = 32  # mode(width=w | INIT1): the CRC restarts at all ones
MAX_VIOLATIONS = 255  # the hardware counter stops here instead of wrapping to 0


class Token:
    def __init__(self, name):
        self.name = name

    def __repr__(self):
        return self.name


# Control entries in a transmit queue. Anything else is a data byte.
RESTART, STOP = Token("RESTART"), Token("STOP")


def crc_send_mask(poly, width, xorout):
    """The `xor` pattern that puts crc ^ xorout on the wire.

    A sender's CRC register follows every bit it sends, CRC bits included,
    so it always equals a listener's. Sending bit k changed feeds a 1 back
    into the register, which changes later bits. This works out, bit by
    bit, the pattern whose net effect on the wire is exactly xorout."""
    top, full = 1 << (width - 1), (1 << width) - 1
    drift, mask = 0, 0  # drift: how the register differs from a plain shift
    for k in range(width):
        flip = (xorout >> (width - 1 - k) & 1) ^ bool(drift & top)
        mask |= flip << k
        drift = (drift << 1) & full ^ (poly if flip else 0)
    return mask


@dataclass
class Ins:
    op: str
    args: dict = field(default_factory=dict)


class Prog:
    """Assembler. Each _emit is a real instruction; step, clocked, jump and
    loop are assembler conveniences that emit bits or branch."""

    def __init__(self, name, pins):
        self.name, self.pins = name, pins
        self.code, self.labels, self.traps, self.holds = [], {}, [], []

    def _emit(self, op, **args):
        self.code.append(Ins(op, args))

    def label(self, name):
        self.labels[name] = len(self.code)

    def trap(self, edge, goto, level=None):
        """Always armed: on edge=(pin, to), with level=(pin, value), jump."""
        self.traps.append((edge, level, goto))

    def hold_trap(self, pin, val, ticks, goto):
        """Always armed: jump once pin has stayed at val for ticks."""
        self.holds.append((pin, val, ticks, goto))

    # The ten instructions

    def set(self, pin, owner, val):
        """Set a pin's drive directly; val None releases it."""
        self._emit("set", pin=pin, owner=owner, val=val)

    def bits(self, pin, owner, n=1, src="tx", dwell=1, sync=False,
             clocked=False, stream=False, free=False, brk=False, keep=False):
        """All wire activity. src is "tx", "crc" or a constant 0 or 1.

        Timebase bits: the owner drives at the bit edge, and everyone samples
        mid-bit and moves on, so instructions run between bits without
        stretching them. Non-owners flag a constant that doesn't match.
        sync: non-owners wait for the line to change to a constant. That sets
        their bit edge to the owner's, so all parties leave the bit on the same
        tick. The line must be at the opposite level beforehand, on every path
        (`check_sync.py` verifies this), or a listener waits forever.
        free: non-owners do not check a constant, for bits where another party
        may legally hold the line, such as a reset starting during recovery.
        clocked: timed by the clock in `mode`, with dwell as the half period.
        stream: refill and store between bytes with no gap. ROLE-DEPENDENT:
        only the clock owner decides to stop.
        keep: with stream, each refill keeps its byte in the queue until the
        byte's last bit goes out, as `load(keep=True)` does.
        brk: a break. The owner drives the pin and its pair low; non-owners
        flag anything else. A break bit bypasses the line code and the coder.
        """
        assert stream or not keep, "keep applies to a stream's refills"
        self._emit("bits", pin=pin, owner=owner, n=n, src=src, dwell=dwell,
                   sync=sync, clocked=clocked, stream=stream,
                   free=free, brk=brk, keep=keep)

    def claim(self, party, pin, otherwise=None):
        """Wait for data to send (only the base role party) or for pin to
        fall. ROLE-DEPENDENT with otherwise: a node that is not sending this
        time becomes otherwise."""
        self._emit("claim", party=party, pin=pin, otherwise=otherwise)

    def load(self, party, imm=None, keep=False):
        """Fill the transmit shifter from the queue, or from imm.

        keep: the byte stays at the head of the queue until its last bit goes
        out. A trap that cuts it off first leaves it there to be sent next
        time, so a party that loads before it knows it will send loses
        nothing."""
        assert imm is None or not keep, "keep applies to a byte from the queue"
        self._emit("load", party=party, imm=imm, keep=keep)

    def store(self, party, lane=0):
        self._emit("store", party=party, lane=lane)

    def branch(self, cond, label):
        """Shared: last0, last1, count0, loop, crc_bad, or always.
        loop decrements the counter and jumps while it is nonzero."""
        self._emit("branch", cond=cond, label=label)

    def choice(self, party, on, label):
        """ROLE-DEPENDENT: only party jumps, when the queue head is in on
        (None means empty). The wire tells the others later."""
        self._emit("choice", party=party, on=on, label=label)

    def match(self, party, shift=0):
        """ROLE-DEPENDENT: party becomes a witness if received bits, shifted
        right, differ from its address register."""
        self._emit("match", party=party, shift=shift)

    def counter(self, n=None, mask=0, cap=0):
        """Load the counter from n, or from masked received bits, up to cap."""
        self._emit("counter", n=n, mask=mask, cap=cap)

    def mode(self, **fields):
        """Write configuration: msb, resync, stuff, poly, width, on_error,
        lose_to, clk, clk_owner, cpol, cpha, lane2, div, pair, nrzi, resid,
        on_break, xor. A lose_to other than the default is ROLE-DEPENDENT. Setting
        stuff above 0 restarts the coder; writing width restarts the CRC.
        pair: timed bits drive this pin as the complement of the bit's pin.
        nrzi: a 0 is a change of level and a 1 is none.
        resid: the CRC value that crc_bad accepts.
        on_break: where a listener jumps when it samples both pins of a pair
        low in an ordinary bit. ROLE-DEPENDENT: the owner does not jump.
        xor: bit k of this pattern is XORed onto bit k of a `bits` with
        src="crc" as it is sent. `crc_send_mask` works it out.
        Hardware writes one field per instruction word, so this emits one
        instruction for each field."""
        for name, value in fields.items():
            self._emit("mode", **{name: value})

    # Assembler conveniences

    def step(self, pin, owner, val, dwell, sync=False, free=False):
        self.bits(pin, owner, src=val, dwell=dwell, sync=sync, free=free)

    def clocked(self, pin, owner, n, half, stream=False, keep=False):
        self.bits(pin, owner, n=n, dwell=half, clocked=True, stream=stream, keep=keep)

    def jump(self, label):
        self.branch("always", label)

    def loop(self, label):
        self.branch("loop", label)

    def role_dependent_count(self):
        count = 0
        for ins in self.code:
            count += ins.op in ("choice", "match")
            count += ins.op == "claim" and ins.args["otherwise"] is not None
            count += ins.op == "bits" and ins.args["stream"]
            count += ins.op == "mode" and bool(ins.args.get("lose_to"))
            count += ins.op == "mode" and ins.args.get("on_break") is not None
        return count


class Bus:
    def __init__(self, pins, pull=1):
        """pull: what a push-pull pin reads while nothing drives it. An
        open-drain pin always has a pull-up."""
        self.pins, self.pull = pins, pull
        self.agents, self.trace = [], []
        self.wire = {p: 1 if open_drain else pull for p, open_drain in pins.items()}
        self.contentions = 0

    def add(self, *agents):
        self.agents.extend(agents)

    def _resolve(self):
        for pin, open_drain in self.pins.items():
            drives = [a.out[pin] for a in self.agents if a.out.get(pin) is not None]
            if open_drain:
                self.wire[pin] = 0 if 0 in drives else 1
            else:
                if len(set(drives)) > 1:
                    self.contentions += 1
                self.wire[pin] = drives[0] if drives else self.pull

    def tick(self):
        self._resolve()
        self.trace.append(dict(self.wire))
        for agent in self.agents:
            agent.tick()

    def run(self, ticks):
        for _ in range(ticks):
            self.tick()


def _wait(n):
    for _ in range(n):
        yield


class Hart:
    def __init__(self, prog, role, bus, addr=None, tx=(), fault=None):
        """fault: this hart is an adversary. It drives the wrong level for
        the timed bit it owns with this number, counting from 0, once."""
        self.prog, self.base_role, self.role = prog, role, role
        self.fault, self.owned = fault, 0
        self.bus, self.addr = bus, addr
        self.out = {}
        self.tx_q, self.rx_q, self.seen = deque(tx), deque(), deque()
        self.tx, self.rx, self.last, self.count = 0, [0, 0], 0, 0
        self.keep = 0  # bits of a kept byte still to go out before it leaves the queue
        self.partial, self.violations, self.arb_lost = 0, 0, False
        self.k = 0  # which bit of the current `bits` instruction
        self.held = {}
        self.now, self.edge, self.dwell = 0, 0, 1
        self.last_fall = -10**9
        self.crc, self.run_len, self.run_val = 0, 0, None
        self.cfg = dict(msb=False, resync=None, stuff=0, poly=0, width=0,
                        on_error=None, lose_to=WITNESS, clk=None, clk_owner=None,
                        cpol=0, cpha=0, lane2=None, div=0, pair=None,
                        nrzi=False, resid=0, on_break=None, xor=0)
        self.s1 = dict(bus.wire)
        self.pin = dict(bus.wire)
        self.armed = dict(bus.wire)  # pin levels when last sampled
        self.gen = self._run(0)

    def tick(self):
        prev = self.pin
        self.pin, self.s1 = self.s1, dict(self.bus.wire)
        self.now += 1
        watched = self.cfg["resync"]
        if watched and prev[watched] == 1 and self.pin[watched] == 0:
            self.last_fall = self.now
        for (edge_pin, to), level, goto in self.prog.traps:
            fired = prev[edge_pin] != to and self.pin[edge_pin] == to
            if fired and (level is None or self.pin[level[0]] == level[1]):
                self._fire(goto)
                break
        for i, (pin, val, ticks, goto) in enumerate(self.prog.holds):
            # Not held while this hart pulls the line away itself: it sees its
            # own drive two ticks late. An open-drain 1 is a release.
            drive = self.out.get(pin)
            pulling = drive is not None and drive != val and not (
                self.prog.pins[pin] == OPEN_DRAIN and drive == 1)
            held = self.held.get(i, 0) + 1 if self.pin[pin] == val and not pulling else 0
            self.held[i] = held
            if held == ticks:
                self._fire(goto)
        next(self.gen)

    def _violate(self):
        self.violations = min(self.violations + 1, MAX_VIOLATIONS)

    def _fire(self, goto):
        if self.partial:  # a frame ended mid-byte
            self._violate()
        self.partial, self.role, self.edge = 0, self.base_role, self.now
        self.keep = 0  # a kept byte cut off here stays queued
        self.armed = dict(self.pin)
        self.gen = self._run(self.prog.labels[goto])

    def _mine(self, party):
        if party == ALL:
            return self.role != WITNESS
        return self.role == party

    def _drive(self, pin, val):
        self.out[pin] = val

    def _settled(self, pin, val):
        """Open-drain: a released line may be held low by someone else."""
        if self.prog.pins[pin] == OPEN_DRAIN:
            while self.pin[pin] != val:
                yield

    def _run(self, pc):
        timed = {"bits", "claim"}
        code, labels = self.prog.code, self.prog.labels
        while True:
            yield  # instruction fetch
            ins = code[pc]
            pc += 1
            if ins.op in timed:
                yield from getattr(self, "_" + ins.op)(**ins.args)
            else:
                target = getattr(self, "_" + ins.op)(**ins.args)
                if target is not None:
                    pc = labels[target]

    # Instant instructions

    def _set(self, pin, owner, val):
        if self._mine(owner):
            self._drive(pin, val)

    def _load(self, party, imm, keep):
        if self._mine(party):
            self.keep = 0
            if imm is not None:
                self.tx = imm
            elif keep and self.tx_q:
                self.tx, self.keep = self.tx_q[0], 8
            else:
                self.tx = self.tx_q.popleft() if self.tx_q else 0xFF

    def _store(self, party, lane):
        if self._mine(party):
            self.rx_q.append(self.rx[lane])
        elif self.role == WITNESS:
            self.seen.append(self.rx[lane])

    def _branch(self, cond, label):
        if cond == "loop":
            if self.count:  # a counter at 0 stays there, as in the hardware
                self.count -= 1
            taken = self.count > 0
        elif cond == "crc_bad":
            taken = self.crc != self.cfg["resid"]
            if taken:
                self._violate()
        else:
            taken = {"always": True, "last0": self.last == 0, "last1": self.last == 1,
                     "count0": self.count == 0}[cond]
        return label if taken else None

    def _choice(self, party, on, label):
        if not self._mine(party):
            return None
        head = self.tx_q[0] if self.tx_q else None
        if head in on:
            if isinstance(head, Token):
                self.tx_q.popleft()
            return label
        return None

    def _match(self, party, shift):
        if self._mine(party) and (self.rx[0] >> shift) != self.addr:
            self.role = WITNESS

    def _counter(self, n, mask, cap):
        self.count = n if n is not None else min(self.rx[0] & mask, cap)

    def _mode(self, **fields):
        self.cfg.update(fields)
        if fields.get("stuff"):
            self.run_len, self.run_val = 0, None
        if fields.get("stuff") or "width" in fields:
            width = self.cfg["width"]
            self.crc = (1 << (width & 31)) - 1 if width & INIT1 else 0

    # Timed instructions

    def _claim(self, party, pin, otherwise):
        eligible = self.base_role == party
        while not (eligible and self.tx_q) and self.pin[pin] == 1:
            yield
        if eligible and otherwise is not None:
            sending = self.tx_q and self.pin[pin] == 1
            self.role = party if sending else otherwise

    def _bits(self, pin, owner, n, src, dwell, sync, clocked, stream, free, brk, keep):
        if clocked:
            yield from self._clocked_bits(pin, owner, n, dwell, stream, keep)
            return
        for k in range(n):
            self.partial = self.k = k
            if brk:
                yield from self._timed_bit(pin, owner, 0, dwell, sync, free, brk=True)
            else:
                yield from self._coded_bit(pin, owner, src, dwell, sync, free)
        self.partial = 0

    # One shifter

    def _next_bit(self, src):
        if src == "tx":
            if self.cfg["msb"]:
                val, self.tx = (self.tx >> 7) & 1, (self.tx << 1) & 0xFF
            else:
                val, self.tx = self.tx & 1, self.tx >> 1
            if self.keep:
                self.keep -= 1
                if not self.keep and self.tx_q:
                    self.tx_q.popleft()  # its last bit is out
            return val
        if src == "crc":
            top = self.crc >> ((self.cfg["width"] & 31) - 1)
            return (top ^ self.cfg["xor"] >> self.k) & 1
        return src

    def _shift_in(self, lane, seen):
        self.last = seen
        if self.cfg["msb"]:
            self.rx[lane] = ((self.rx[lane] << 1) | seen) & 0xFF
        else:
            self.rx[lane] = (self.rx[lane] >> 1) | (seen << 7)

    def _lose(self, pin, also=None):
        self.role, self.arb_lost = self.cfg["lose_to"], True
        self.tx_q.clear()
        self.keep = 0
        self._put(pin, None)
        if also:
            self._drive(also, None)

    # Timebase bits

    def _resync(self, val):
        """A listener re-aligns its bit timing on a nearby falling edge."""
        if val is None and abs(self.last_fall - self.edge) <= self.dwell // 4:
            self.edge = self.last_fall

    def _sync_bit(self, pin, val):
        """Wait for the line to change to val. Anything this hart still drives
        is held to the edge. The detected change sets the bit edge."""
        while True:
            if self.now >= self.edge:
                self._put(pin, None)
            level = self.pin[pin]
            if level == val and self.armed[pin] != val:
                break
            if level != val:
                self.armed[pin] = level
            yield
        self.edge = self.now - SYNC_LAG

    def _check(self, src, seen):
        if src in (0, 1) and seen != src:
            self._violate()

    def _put(self, pin, level, brk=False):
        """Drive or release a timed bit's pin and, with a pair, its complement.
        A break drives both low."""
        self._drive(pin, level)
        pair = self.cfg["pair"]
        if pair:
            self._drive(pair, level if level is None or brk else 1 - level)

    def _timed_bit(self, pin, owner, src, dwell, sync, free=False, data=None, brk=False):
        mine, faulty = self._mine(owner), False
        nrzi = self.cfg["nrzi"] and not brk
        pair = self.cfg["pair"]
        self.dwell = dwell
        val = self._next_bit(src) if mine else None
        level = val
        if sync and not mine:
            # Under NRZI the awaited change is away from the level last sampled.
            yield from self._sync_bit(pin, 1 - self.armed[pin] if nrzi else src)
        else:
            # A bit that follows another of this instruction, or a stuff bit,
            # starts on the tick after the one before it ended at the soonest,
            # as in the hardware. It matters only when that bit ended at or
            # past this one's edge: an owner held off by someone else, or a
            # sync bit of 1 or 2 ticks.
            if (self.k > 0 or data is not None) and self.now >= self.edge:
                yield
            while self.now < self.edge:
                self._resync(val)
                yield
            if self.now > self.edge:
                self.edge = self.now  # idle or late: this bit sets the timing
            if mine:
                if nrzi:  # a 1 keeps the line level, a 0 changes it
                    level = self.pin[pin] ^ 1 ^ val
                if self.fault is not None:
                    if self.owned == self.fault:  # the adversary's one wrong bit
                        level, self.fault, faulty = 1 - level, None, True
                    self.owned += 1
                self._put(pin, level, brk)
        while self.now < self.edge + dwell // 2:
            self._resync(val)
            if not mine:
                self._put(pin, None)
            yield
        if not mine:
            self._put(pin, None)
        raw = self.pin[pin]
        seen = int(raw == self.armed[pin]) if nrzi else raw
        broke = raw == 0 and (not pair or self.pin[pair] == 0)
        self.armed = dict(self.pin)
        self.edge += dwell
        if pair and broke and not mine and not brk and self.cfg["on_break"] is not None:
            if self.partial:  # the break cut a byte short
                self._violate()
            self.partial = 0
            self.gen = self._run(self.prog.labels[self.cfg["on_break"]])
            yield  # this generator is abandoned here
        if src in ("tx", "crc"):  # constants and stuff bits are framing, not data
            self._shift_in(0, seen)
        is_data = data if data is not None else src in ("tx", "crc")
        if not mine:
            if brk:
                if not free and not broke:
                    self._violate()
            elif not free:
                self._check(src, seen)
        elif is_data:
            if self.cfg["lose_to"] and val == 1 and seen == 0 and not faulty:
                self._lose(pin)
        else:
            yield from self._settled(pin, level)
        # The coder follows the bit an owner meant to send, not its readback:
        # a bit corrupted on the wire must not end up in the sender's own CRC.
        return val if mine and self._mine(owner) else seen

    def _coded_bit(self, pin, owner, src, dwell, sync, free):
        seen = yield from self._timed_bit(pin, owner, src, dwell, sync, free)  # the coded bit
        stuff = self.cfg["stuff"]
        if not stuff:
            return
        width = self.cfg["width"] & 31
        feedback = seen ^ ((self.crc >> (width - 1)) & 1)
        self.crc = (self.crc << 1) & ((1 << width) - 1)
        if feedback:
            self.crc ^= self.cfg["poly"]
        # The run count has 4 bits and wraps, as in the hardware. Only a run
        # left past the stuffing length by a stuffing error gets that far.
        self.run_len = (self.run_len + 1) & 15 if seen == self.run_val else 1
        self.run_val = seen
        if self.run_len == stuff & 15 and (seen or not stuff & ONES):
            extra = yield from self._timed_bit(pin, owner, 1 - seen, dwell, False, False,
                                               data=True)
            if extra == seen:
                self._violate()
                self.partial = 0
                self.gen = self._run(self.prog.labels[self.cfg["on_error"]])
                yield  # this generator is abandoned here
            self.run_val, self.run_len = extra, 1

    # Clocked bits

    def _lanes_out(self, lanes):
        for pin, owner in lanes:
            if self._mine(owner):
                self._drive(pin, self._next_bit("tx"))
            else:
                self._drive(pin, None)

    def _sample(self, clk, lanes):
        for i, (pin, owner) in enumerate(lanes):
            seen = self.pin[pin]
            self._shift_in(i, seen)
            lost = self.out.get(pin) == 1 and seen == 0
            if lost and self._mine(owner) and self.prog.pins[pin] == OPEN_DRAIN:
                self._lose(pin, clk)

    def _clock(self, clk, owner, level, half):
        if self._mine(owner):
            yield from _wait(half - 1)
            self._drive(clk, level)
            yield from self._settled(clk, level)
        else:
            self._drive(clk, None)
            while self.pin[clk] != level:
                yield

    def _store_incoming(self, lanes):
        stored = None
        for i, (pin, owner) in enumerate(lanes):
            if not self._mine(owner):
                if self.role == WITNESS:
                    self.seen.append(self.rx[i])
                else:
                    # The receive queue takes one byte a store, so a party
                    # that owns neither lane keeps the second lane's byte.
                    stored = self.rx[i]
        if stored is not None:
            self.rx_q.append(stored)

    def _refill(self, lanes, keep):
        if any(self._mine(owner) for pin, owner in lanes):
            self.keep = 0
            if keep and self.tx_q:
                self.tx, self.keep = self.tx_q[0], 8
            else:
                self.tx = self.tx_q.popleft() if self.tx_q else 0xFF

    def _clocked_bits(self, pin, owner, n, half, stream, keep):
        cfg = self.cfg
        clk, clk_owner, cpha = cfg["clk"], cfg["clk_owner"], cfg["cpha"]
        active, idle = 1 - cfg["cpol"], cfg["cpol"]
        lanes = [(pin, owner)] + ([cfg["lane2"]] if cfg["lane2"] else [])
        while self._mine(clk_owner) and self.now < self.edge:
            yield  # everyone else is timed by the clock itself
        while True:
            for k in range(n):
                self.partial = k
                if cpha == 0:
                    self._lanes_out(lanes)
                    yield from self._clock(clk, clk_owner, active, half)
                    self._sample(clk, lanes)
                    yield from self._clock(clk, clk_owner, idle, half)
                else:
                    yield from self._clock(clk, clk_owner, active, half)
                    self._lanes_out(lanes)
                    yield from self._clock(clk, clk_owner, idle, half)
                    self._sample(clk, lanes)
                self.armed = dict(self.pin)
                yield  # data never changes on the same tick as the clock edge
            self.partial = 0
            if not stream:
                return
            self._store_incoming(lanes)
            if self._mine(clk_owner) and not self.tx_q:
                return
            self._refill(lanes, keep)
