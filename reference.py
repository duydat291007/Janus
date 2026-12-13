"""Independent reference devices and wire decoders.

Written from the protocol definitions and sharing no logic with janus.py, so
they can catch a Janus program that is self-consistent but wrong. They read
wires directly, with no synchronizer delay, like an ideal device.
"""


def _wait(n):
    for _ in range(n):
        yield


class Agent:
    def __init__(self, bus):
        self.bus, self.out, self.gen = bus, {}, None

    def tick(self):
        if self.gen:
            next(self.gen, None)


class UartSender(Agent):
    def __init__(self, bus, data, bit):
        super().__init__(bus)
        self.gen = self._go(data, bit)

    def _go(self, data, bit):
        self.out["TX"] = 1
        yield from _wait(round(bit))
        total = 0.0  # fractional bit lengths, for baud-error tests
        done = 0

        def hold(level):
            nonlocal total, done
            self.out["TX"] = level
            total += bit
            ticks = round(total) - done
            done += ticks
            return _wait(ticks)

        for byte in data:
            yield from hold(0)
            for i in range(8):
                yield from hold((byte >> i) & 1)
            yield from hold(1)


class SpiController(Agent):
    def __init__(self, bus, data, half, cpol=0, cpha=0):
        super().__init__(bus)
        self.got = []
        self.gen = self._go(data, half, cpol, cpha)

    def _go(self, data, half, cpol, cpha):
        out = self.out
        out.update(CS=1, SCK=cpol, MOSI=0)
        yield from _wait(4 * half)
        out["CS"] = 0
        yield from _wait(half)
        for byte in data:
            value = 0
            for i in range(7, -1, -1):
                if cpha == 0:
                    out["MOSI"] = (byte >> i) & 1
                    yield from _wait(half)
                    value = value << 1 | self.bus.wire["MISO"]
                    out["SCK"] = 1 - cpol
                    yield from _wait(half)
                    out["SCK"] = cpol
                else:
                    out["SCK"] = 1 - cpol
                    out["MOSI"] = (byte >> i) & 1
                    yield from _wait(half)
                    value = value << 1 | self.bus.wire["MISO"]
                    out["SCK"] = cpol
                    yield from _wait(half)
            self.got.append(value)
        yield from _wait(half)
        out["CS"] = 1


class SpiTarget:
    def __init__(self, bus, data, cpol=0, cpha=0):
        self.bus, self.out = bus, {}
        self.data, self.cpol, self.cpha = list(data), cpol, cpha
        self.got, self.sr, self.count = [], 0, 0
        self.selected, self.prev_sck = False, cpol
        self.tx, self.out_bit = 0xFF, 0

    def _next_bit(self):
        if self.out_bit == 0:
            self.tx = self.data.pop(0) if self.data else 0xFF
        self.out["MISO"] = (self.tx >> (7 - self.out_bit)) & 1
        self.out_bit = (self.out_bit + 1) % 8

    def _capture(self):
        self.sr = (self.sr << 1 | self.bus.wire["MOSI"]) & 0xFF
        self.count += 1
        if self.count == 8:
            self.got.append(self.sr)
            self.count = 0

    def tick(self):
        wire = self.bus.wire
        if wire["CS"] == 1:
            self.selected = False
            self.out["MISO"] = None
            self.prev_sck = wire["SCK"]
            return
        if not self.selected:
            self.selected, self.count, self.out_bit = True, 0, 0
            if self.cpha == 0:
                self._next_bit()
        sck = wire["SCK"]
        if sck != self.prev_sck:
            leading = sck != self.cpol
            if leading == (self.cpha == 0):
                self._capture()
            else:
                self._next_bit()
        self.prev_sck = sck


class I2cController(Agent):
    """script items: ("write", addr, bytes), ("read", addr, n),
    ("restart_write", addr, bytes), ("restart_read", addr, n), ("stop",),
    ("bad_stop_after_bits", addr, n)"""

    def __init__(self, bus, script, half):
        super().__init__(bus)
        self.half, self.got, self.acks = half, [], []
        self.gen = self._go(script)

    def _sda(self, level):
        self.out["SDA"] = None if level else 0

    def _scl(self, level):
        self.out["SCL"] = None if level else 0

    def _start(self):
        self._sda(0)
        yield from _wait(self.half)
        self._scl(0)
        yield from _wait(self.half)

    def _restart(self):
        self._sda(1)
        yield from _wait(self.half)
        self._scl(1)
        yield from _wait(self.half)
        yield from self._start()

    def _bit(self, level):
        self._sda(level)
        yield from _wait(self.half)
        self._scl(1)
        while self.bus.wire["SCL"] == 0:  # honour clock stretching
            yield
        yield from _wait(self.half)
        self.sampled = self.bus.wire["SDA"]
        self._scl(0)
        yield

    def _write(self, byte):
        for i in range(7, -1, -1):
            yield from self._bit((byte >> i) & 1)
        yield from self._bit(1)
        self.acks.append(self.sampled == 0)

    def _read(self, ack):
        value = 0
        for _ in range(8):
            yield from self._bit(1)
            value = value << 1 | self.sampled
        self.got.append(value)
        yield from self._bit(0 if ack else 1)

    def _stop(self):
        self._sda(0)
        yield from _wait(self.half)
        self._scl(1)
        while self.bus.wire["SCL"] == 0:
            yield
        yield from _wait(self.half)
        self._sda(1)
        yield from _wait(self.half)

    def _go(self, script):
        yield from _wait(4 * self.half)
        for item in script:
            kind = item[0]
            if kind == "stop":
                yield from self._stop()
                continue
            if kind == "bad_stop_after_bits":
                yield from self._start()
                for i in range(item[2]):
                    yield from self._bit(1)
                yield from self._stop()
                continue
            yield from (self._restart() if kind.startswith("restart")
                        else self._start())
            read = kind.endswith("read")
            yield from self._write(item[1] << 1 | read)
            if read:
                for i in range(item[2]):
                    yield from self._read(i < item[2] - 1)
            else:
                for byte in item[2]:
                    yield from self._write(byte)


class I2cTarget:
    def __init__(self, bus, addr, data=(), stretch=0):
        self.bus, self.addr, self.out = bus, addr, {}
        self.data, self.got, self.stretch = list(data), [], stretch
        self.state, self.count, self.sr, self.read = "idle", 0, 0, False
        self.tx, self.hold = 0, 0
        self.prev = dict(bus.wire)

    def _sda(self, level):
        self.out["SDA"] = None if level else 0

    def _send_bit(self):
        self._sda((self.tx >> (7 - self.count)) & 1)

    def _falling(self):
        if self.state in ("addr", "wdata") and self.count == 8:
            if self.state == "addr":
                if self.sr >> 1 != self.addr:
                    self.state = "idle"
                    return
                self.read = bool(self.sr & 1)
            else:
                self.got.append(self.sr)
            self._sda(0)
            self.state = "ack"
        elif self.state == "ack":
            self.count, self.sr = 0, 0
            self.hold = self.stretch
            if self.hold:
                self.out["SCL"] = 0
            if self.read:
                self.tx = self.data.pop(0) if self.data else 0xFF
                self.state = "rdata"
                self._send_bit()
            else:
                self._sda(1)
                self.state = "wdata"
        elif self.state == "rdata":
            self.count += 1
            if self.count == 8:
                self._sda(1)
                self.state = "mack"
            else:
                self._send_bit()
        elif self.state == "mack":
            if self.master_ack:
                self.tx = self.data.pop(0) if self.data else 0xFF
                self.count, self.state = 0, "rdata"
                self._send_bit()
            else:
                self.state = "idle"

    def tick(self):
        wire, prev = self.bus.wire, self.prev
        if self.hold:
            self.hold -= 1
            if not self.hold:
                self.out["SCL"] = None
        if prev["SCL"] and wire["SCL"] and prev["SDA"] != wire["SDA"]:
            self._sda(1)
            self.count, self.sr = 0, 0
            self.state = "addr" if wire["SDA"] == 0 else "idle"
        elif wire["SCL"] and not prev["SCL"]:
            if self.state in ("addr", "wdata"):
                self.sr = (self.sr << 1 | wire["SDA"]) & 0xFF
                self.count += 1
            elif self.state == "mack":
                self.master_ack = wire["SDA"] == 0
        elif prev["SCL"] and not wire["SCL"]:
            self._falling()
        self.prev = dict(wire)


def decode_uart(trace, bit, pin="TX"):
    """Return (bytes, framing_errors)."""
    line = [t[pin] for t in trace]
    out, errors, i = [], 0, 1
    while i < len(line):
        if line[i - 1] == 1 and line[i] == 0:
            at = lambda n: line[min(i + int((n + 0.5) * bit), len(line) - 1)]
            out.append(sum(at(n + 1) << n for n in range(8)))
            errors += at(9) != 1
            i += int(9.5 * bit)
        i += 1
    return out, errors


def decode_spi(trace, cpol=0, cpha=0):
    """Return list of (mosi, miso) bytes, read on the sampling edge."""
    out, mosi, miso, count = [], 0, 0, 0
    for prev, now in zip(trace, trace[1:]):
        if now["CS"] == 1:
            count = 0
            continue
        if prev["SCK"] != now["SCK"]:
            leading = now["SCK"] != cpol
            if leading == (cpha == 0):
                mosi = (mosi << 1 | prev["MOSI"]) & 0xFF
                miso = (miso << 1 | prev["MISO"]) & 0xFF
                count += 1
                if count == 8:
                    out.append((mosi, miso))
                    count = 0
    return out


def decode_i2c(trace):
    """Return events: "S", "P", and (byte, acked) tuples."""
    events, bits = [], []
    for prev, now in zip(trace, trace[1:]):
        if prev["SCL"] and now["SCL"] and prev["SDA"] != now["SDA"]:
            events.append("S" if now["SDA"] == 0 else "P")
            bits = []
        elif now["SCL"] and not prev["SCL"]:
            bits.append(now["SDA"])
            if len(bits) == 9:
                value = sum(b << (7 - i) for i, b in enumerate(bits[:8]))
                events.append((value, bits[8] == 0))
                bits = []
    return events


class OneWireController(Agent):
    """Standard-speed timings. script items: ("reset",), ("write", byte),
    ("read", n), ("long_low", ticks)."""

    def __init__(self, bus, script):
        super().__init__(bus)
        self.presence, self.got = [], []
        self.gen = self._go(script)

    def _pulse(self, low, high):
        self.out["DQ"] = 0
        yield from _wait(low)
        self.out["DQ"] = None
        yield from _wait(high)

    def _go(self, script):
        yield from _wait(50)
        for item in script:
            if item[0] == "reset":
                self.out["DQ"] = 0
                yield from _wait(480)
                self.out["DQ"] = None
                yield from _wait(70)
                self.presence.append(self.bus.wire["DQ"] == 0)
                yield from _wait(410)
            elif item[0] == "write":
                for i in range(8):
                    bit = (item[1] >> i) & 1
                    yield from self._pulse(6, 64) if bit else self._pulse(60, 10)
            elif item[0] == "read":
                for _ in range(item[1]):
                    value = 0
                    for i in range(8):
                        self.out["DQ"] = 0
                        yield from _wait(6)
                        self.out["DQ"] = None
                        yield from _wait(9)
                        value |= self.bus.wire["DQ"] << i
                        yield from _wait(55)
                    self.got.append(value)
            elif item[0] == "long_low":
                yield from self._pulse(item[1], 80)


class OneWireTarget:
    """Target that sends rom after receiving one command byte."""

    def __init__(self, bus, rom):
        self.bus, self.out, self.rom = bus, {}, rom
        self.got, self.state, self.low = [], "idle", 0
        self.prev, self.since_rise, self.bit, self.sr = 1, 0, 0, 0
        self.hold = 0

    def _falling(self):
        if self.state == "read":
            byte = self.rom[self.bit // 8] if self.bit // 8 < len(self.rom) else 0xFF
            if not (byte >> (self.bit % 8)) & 1:
                self.out["DQ"], self.hold = 0, 30
            self.bit += 1

    def tick(self):
        dq = self.bus.wire["DQ"]
        if self.hold:
            self.hold -= 1
            if not self.hold:
                self.out["DQ"] = None
        if dq == 0 and self.prev == 1:
            self.low = 0
            self._falling()
        if dq == 0:
            self.low += 1
            if self.state == "cmd" and self.low == 30:
                self.sr = self.sr >> 1 | (0x80 if self.bus.wire["DQ"] else 0)
                self.bit += 1
        # A write-0 is still low at 30 and a write-1 has already risen.
        if dq == 1 and self.state == "cmd" and self.prev == 0 and self.low < 30:
            self.sr = self.sr >> 1 | 0x80
            self.bit += 1
        if self.state == "cmd" and self.bit == 8:
            self.got.append(self.sr)
            self.state, self.bit = "read", 0
        if dq == 1 and self.prev == 0 and self.low >= 300:
            self.state, self.since_rise = "presence", 0
        if self.state == "presence":
            self.since_rise += 1
            if self.since_rise == 30:
                self.out["DQ"], self.hold = 0, 120
            elif self.since_rise == 200:
                self.state, self.bit, self.sr = "cmd", 0, 0
        self.prev = dq


def decode_onewire(trace):
    """Return events: "R", "P", and bytes, from low-pulse widths alone."""
    pulses, start = [], None
    for i in range(1, len(trace)):
        if trace[i - 1]["DQ"] == 1 and trace[i]["DQ"] == 0:
            start = i
        elif trace[i - 1]["DQ"] == 0 and trace[i]["DQ"] == 1 and start is not None:
            pulses.append((start, i - start))
    events, bits, last_end, after_reset = [], [], 0, False
    for begin, width in pulses:
        if width >= 300:
            events.append("R")
            bits, after_reset = [], True
        elif after_reset:
            after_reset = False
            if begin - last_end < 80 and width >= 60:
                events.append("P")
        else:
            bits.append(0 if width >= 15 else 1)
            if len(bits) == 8:
                events.append(sum(b << n for n, b in enumerate(bits)))
                bits = []
        last_end = begin + width
    return events


def crc15(bits):
    crc = 0
    for bit in bits:
        feedback = bit ^ ((crc >> 14) & 1)
        crc = (crc << 1) & 0x7FFF
        if feedback:
            crc ^= 0x4599
    return crc


def can_body(can_id, data, crc_xor=0):
    """Unstuffed bits, SOF through the CRC sequence."""
    bits = [0]
    bits += [(can_id >> i) & 1 for i in range(10, -1, -1)]
    bits += [0, 0, 0]  # RTR, IDE, r0
    bits += [(len(data) >> i) & 1 for i in range(3, -1, -1)]
    for byte in data:
        bits += [(byte >> i) & 1 for i in range(7, -1, -1)]
    crc = crc15(bits) ^ crc_xor
    return bits + [(crc >> i) & 1 for i in range(14, -1, -1)]


def can_stuff(bits):
    out, run, prev = [], 0, None
    for bit in bits:
        out.append(bit)
        run = run + 1 if bit == prev else 1
        prev = bit
        if run == 5:
            prev = 1 - bit
            out.append(prev)
            run = 1
    return out


def can_wire(can_id, data, crc_xor=0):
    """Whole frame as sent: stuffed body, then delimiter, ACK slot and tail."""
    return can_stuff(can_body(can_id, data, crc_xor)) + [1] * 13


class CanParser:
    """Feed sampled wire bits; recovers the frame and removes stuff bits."""

    def __init__(self):
        self.body, self.tail = [], []
        self.run, self.prev, self.stuff_error = 0, None, False

    def _length(self):
        if len(self.body) < 19:
            return None
        dlc = int("".join(map(str, self.body[15:19])), 2)
        return 19 + 8 * min(dlc, 8) + 15

    def feed(self, bit):
        if self.run == 5:
            self.stuff_error |= bit == self.prev
            self.prev, self.run = bit, 1
            return
        if self._length() == len(self.body):
            self.tail.append(bit)
            return
        self.body.append(bit)
        self.run = self.run + 1 if bit == self.prev else 1
        self.prev = bit

    def await_ack(self):
        return len(self.tail) == 1

    def done(self):
        return len(self.tail) >= 10

    def frame(self):
        bits, size = self.body, self._length()
        value = lambda a, b: int("".join(map(str, bits[a:b])), 2)
        data = [value(i, i + 8) for i in range(19, size - 15, 8)]
        return {"id": value(1, 12), "data": data,
                "crc_ok": crc15(bits) == 0, "acked": self.tail[1] == 0}


class CanSender(Agent):
    def __init__(self, bus, bits, bit, arb_end=0, start=0):
        super().__init__(bus)
        self.lost, self.acked = False, None
        self.gen = self._go(bits, bit, arb_end, start)

    def _go(self, bits, bit, arb_end, start):
        for _ in range(start):
            if self.bus.wire["BUS"] == 0:
                break
            yield
        total, done = 0.0, 0
        for i, level in enumerate(bits):
            self.out["BUS"] = None if level else 0
            total += bit
            ticks = round(total) - done
            done += ticks
            yield from _wait(ticks // 2)
            seen = self.bus.wire["BUS"]
            if i < arb_end and level == 1 and seen == 0:
                self.lost = True
                self.out["BUS"] = None
                return
            if i == len(bits) - 12:
                self.acked = seen == 0
            yield from _wait(ticks - ticks // 2)
        self.out["BUS"] = None


class CanReceiver:
    """Live receiver: hard sync, edge resync, destuffing, and the ACK slot."""

    def __init__(self, bus, bit):
        self.bus, self.bit, self.out = bus, bit, {}
        self.frames, self.parser, self.phase, self.prev = [], None, 0, 1
        self.ack_state = None

    def tick(self):
        level = self.bus.wire["BUS"]
        falling = self.prev == 1 and level == 0
        self.prev = level
        if self.parser is None:
            if falling:
                self.parser, self.phase, self.ack_state = CanParser(), 0, None
            return
        if falling and self.ack_state is None and (
                self.phase <= self.bit // 4 or self.phase >= self.bit * 3 // 4):
            self.phase = 0
        self.phase += 1
        if self.phase >= self.bit:
            self.phase = 0
            if self.ack_state == "armed":
                self.out["BUS"], self.ack_state = 0, "driving"
            elif self.ack_state == "driving":
                self.out["BUS"], self.ack_state = None, "sent"
        if self.phase == self.bit // 2:
            self.parser.feed(level)
            if self.parser.await_ack() and self.ack_state is None:
                frame_good = crc15(self.parser.body) == 0
                self.ack_state = "armed" if frame_good else "sent"
            if self.parser.done():
                self.frames.append(self.parser.frame())
                self.parser = None


def decode_can(trace, bit):
    """Offline decode with a fixed sample point after each start-of-frame."""
    frames, parser, i, recessive = [], None, 0, bit
    line = [t["BUS"] for t in trace]
    while i < len(line) - bit:
        if parser is None:
            if line[i] == 0 and recessive >= bit:
                parser, start, n = CanParser(), i, 0
            recessive = recessive + 1 if line[i] else 0
            i += 1
            continue
        i = start + n * bit + bit // 2
        if i >= len(line):
            break
        parser.feed(line[i])
        n += 1
        if parser.done():
            frames.append(parser.frame())
            parser, recessive = None, 0
            i += 1
    return frames


# Low-speed USB, packet layer. Written from USB 2.0 chapters 7 and 8: NRZI
# (a 0 is a transition, a 1 is none), a stuffed 0 after six 1s, LSB first,
# CRC5 and CRC16 sent inverted, and an SE0 end of packet. Low-speed J is D+ low
# and D- high; K is the reverse; SE0 is both low.

PID_OUT, PID_IN, PID_SETUP = 0x1, 0x9, 0xD
PID_DATA0, PID_DATA1, PID_ACK, PID_NAK = 0x3, 0xB, 0x2, 0xA
J, K, SE0 = (0, 1), (1, 0), (0, 0)


def usb_crc5(bits):
    crc = 0x1F
    for bit in bits:
        feedback = bit ^ (crc >> 4 & 1)
        crc = (crc << 1) & 0x1F
        if feedback:
            crc ^= 0x05
    return crc ^ 0x1F


def usb_crc16(data):
    crc = 0xFFFF
    for byte in data:
        for i in range(8):
            feedback = (byte >> i & 1) ^ (crc >> 15 & 1)
            crc = (crc << 1) & 0xFFFF
            if feedback:
                crc ^= 0x8005
    return crc ^ 0xFFFF


def _lsb(value, n):
    return [value >> i & 1 for i in range(n)]


def usb_packet_bits(pid, addr=None, endp=None, data=None, crc16_xor=0):
    """Unstuffed bits after SYNC: PID and its complement, then the fields."""
    bits = _lsb(pid | (~pid & 0xF) << 4, 8)
    if addr is not None:
        fields = _lsb(addr, 7) + _lsb(endp, 4)
        crc = usb_crc5(fields)
        bits += fields + [crc >> (4 - i) & 1 for i in range(5)]
    if data is not None:
        for byte in data:
            bits += _lsb(byte, 8)
        crc = usb_crc16(data) ^ crc16_xor
        bits += [crc >> (15 - i) & 1 for i in range(16)]
    return bits


def usb_stuff(bits):
    out, ones = [], 0
    for bit in bits:
        out.append(bit)
        ones = ones + 1 if bit else 0
        if ones == 6:
            out.append(0)
            ones = 0
    return out


def usb_line(bits, stuff=True, eop=True):
    """Line states for a packet: SYNC, NRZI-coded stuffed bits, then EOP."""
    sync = [0] * 7 + [1]
    body = sync + (usb_stuff(bits) if stuff else bits)
    states, level = [], J
    for bit in body:
        if bit == 0:
            level = K if level == J else J
        states.append(level)
    if eop:
        states += [SE0, SE0, J]
    return states


class UsbBus:
    """The two USB wires with pull resistors: undriven, D+ reads 0 and D- 1."""

    PULL = {"DP": 0, "DM": 1}

    def __init__(self):
        self.pins = {"DP": False, "DM": False}
        self.agents, self.trace = [], []
        self.wire = dict(self.PULL)
        self.contentions = 0

    def add(self, *agents):
        self.agents.extend(agents)

    def tick(self):
        for pin in self.pins:
            drives = [a.out[pin] for a in self.agents if a.out.get(pin) is not None]
            if len(set(drives)) > 1:
                self.contentions += 1
            self.wire[pin] = drives[0] if drives else self.PULL[pin]
        self.trace.append(dict(self.wire))
        for agent in self.agents:
            agent.tick()

    def run(self, ticks):
        for _ in range(ticks):
            self.tick()


class UsbSender(Agent):
    """Drives packets with fractional bit lengths, then releases the wires."""

    def __init__(self, bus, packets, bit, gap=20):
        super().__init__(bus)
        self.gen = self._go(packets, bit, gap)

    def _go(self, packets, bit, gap):
        total, done = 0.0, 0
        for states in packets:
            for dp, dm in states:
                self.out["DP"], self.out["DM"] = dp, dm
                total += bit
                ticks = round(total) - done
                done += ticks
                yield from _wait(ticks)
            self.out = {}
            yield from _wait(gap)
            done += gap
            total += gap


def usb_decode(trace, bit):
    """Offline decoder: finds SYNC, samples mid-bit, undoes NRZI and stuffing,
    and parses each packet. Flags stuffing errors, bad CRCs and a missing EOP."""
    packets, i, n = [], 0, len(trace)
    state = lambda t: (trace[t]["DP"], trace[t]["DM"])
    while i < n:
        if state(i) != K:          # SYNC starts with a J to K transition
            i += 1
            continue
        start, level, bits, ones = i, J, [], 0
        stuff_error, eop, k = False, False, 0
        while True:
            t = start + round(k * bit + bit / 2)
            if t >= n:
                i = n              # the trace ends inside this packet
                break
            now = state(t)
            if now == SE0:
                eop = t + round(bit) < n and state(t + round(bit)) == SE0
                i = t + 2 * round(bit)
                break
            bit_value = 1 if now == level else 0
            level = now
            k += 1
            if ones == 6:
                if bit_value == 1:
                    stuff_error = True
                ones = 0
                continue
            bits.append(bit_value)
            ones = ones + 1 if bit_value else 0
        else:
            i = n
        if len(bits) < 16 or bits[:8] != [0] * 7 + [1]:
            i = max(i, start + 1)
            continue
        body = bits[8:]
        value = lambda a, w: sum(body[a + j] << j for j in range(w))
        pid, check = value(0, 4), value(4, 4)
        packet = {"pid": pid, "pid_ok": check == (~pid & 0xF), "eop": eop,
                  "stuff_error": stuff_error, "start": start}
        if pid in (PID_OUT, PID_IN, PID_SETUP) and len(body) >= 24:
            fields = body[8:19]
            crc = sum(body[19 + j] << (4 - j) for j in range(5))
            packet.update(addr=value(8, 7), endp=value(15, 4), crc_ok=usb_crc5(fields) == crc)
        elif pid in (PID_DATA0, PID_DATA1) and len(body) >= 24:
            nbytes = (len(body) - 24) // 8
            data = [value(8 + 8 * b, 8) for b in range(nbytes)]
            crc = sum(body[8 + 8 * nbytes + j] << (15 - j) for j in range(16))
            packet.update(data=data, crc_ok=usb_crc16(data) == crc)
        packets.append(packet)
    return packets


class UsbDevice(Agent):
    """A device that answers a good data packet with ACK. It finds the end of
    a packet as SE0 followed by J, decodes the wire so far with usb_decode,
    and drives the handshake `turn` bit times after the end of packet."""

    def __init__(self, bus, bit, turn=3.0):
        super().__init__(bus)
        self.bit, self.turn, self.acks = bit, turn, 0
        self.gen = self._go()

    def _go(self):
        prev, handled = J, 0
        while True:
            now = (self.bus.wire["DP"], self.bus.wire["DM"])
            if prev == SE0 and now == J:
                packets = usb_decode(self.bus.trace, self.bit)
                fresh, handled = len(packets) > handled, len(packets)
                last = packets[-1] if packets else {}
                good = (last.get("pid") in (PID_DATA0, PID_DATA1) and last.get("crc_ok")
                        and last["pid_ok"] and last["eop"] and not last["stuff_error"])
                if fresh and good:
                    yield from _wait(round(self.turn * self.bit) - 1)
                    for dp, dm in usb_line(usb_packet_bits(PID_ACK)):
                        self.out = {"DP": dp, "DM": dm}
                        yield from _wait(self.bit)
                    self.out = {}
                    self.acks += 1
            prev = now
            yield


# --- SWD (ARM Serial Wire Debug, ADIv5) ---------------------------------

SWD_OK, SWD_WAIT, SWD_FAULT = 1, 2, 4
SWD_LINE_RESET = [0xFF] * 7  # 56 ones, more than the 50 a line reset needs
SWD_JTAG_TO_SWD = [0x9E, 0xE7]  # 0xE79E, least significant bit first


def swd_parity(value):
    return bin(value).count("1") & 1


def swd_request(apndp, rnw, addr):
    """The request byte, sent least significant bit first: start, APnDP,
    RnW, A[2], A[3], parity of those four, stop, park. addr is A[3:2]."""
    a2, a3 = addr & 1, (addr >> 1) & 1
    bits = [1, apndp, rnw, a2, a3, (apndp + rnw + a2 + a3) & 1, 0, 1]
    return sum(b << i for i, b in enumerate(bits))


def _swd_request_fields(bits):
    """(apndp, rnw, addr) of 8 sampled request bits, or None if the parity,
    stop or park bit is wrong."""
    start, apndp, rnw, a2, a3, parity, stop, park = bits
    if not start or stop or not park or parity != (apndp + rnw + a2 + a3) & 1:
        return None
    return apndp, rnw, a2 | a3 << 1


class _SwdLine:
    """The line state every SWD reader keeps: a line reset is 50 or more
    ones; a request starts with a 1 once the line has been idle (0) after
    one. Before the first line reset, and after a malformed request, the
    reader waits for a line reset."""

    def __init__(self):
        self.ones, self.state, self.bits = 0, "lockout", []

    def sample(self, v):
        """Feed one bit sampled while no response is under way. Returns the
        request's 8 bits when one is complete."""
        self.ones = self.ones + 1 if v else 0
        if self.ones >= 50:
            self.state, self.bits = "reset", []
            return None
        if self.state == "reset":
            if not v:
                self.state = "idle"
        elif self.state == "idle":
            if v:
                self.state, self.bits = "request", [1]
        elif self.state == "request":
            self.bits.append(v)
            if len(self.bits) == 8:
                self.state = "idle"
                return self.bits
        return None


class SwdTarget:
    """An SWD debug port, reduced to what the tests use: DP IDCODE (read 0),
    ABORT (write 0), CTRL/STAT (1), SELECT (write 2), RDBUFF (read 3), and
    one access port whose reads are posted: an AP read returns the value of
    the AP read before it, and RDBUFF the latest. It samples SWDIO as SWCLK
    rises and changes its own output just after, as the ARM specification
    has it. A request with a wrong parity, stop or park bit gets no answer
    and locks the target out until the next line reset. A write whose data
    parity is wrong is dropped and sets WDATAERR (CTRL/STAT bit 7).
    acks: acknowledgements for the next valid requests, then OK."""

    def __init__(self, bus, idcode=0x2BA01477, acks=()):
        self.bus, self.out = bus, {}
        self.idcode, self.acks = idcode, list(acks)
        self.ctrl, self.select, self.rdbuff, self.posted, self.ap = 0, 0, 0, 0, {}
        self.line, self.plan, self.write = _SwdLine(), [], None
        self.prev_clk = 1
        self.log = []  # (apndp, rnw, addr, ack, value)

    def _read(self, apndp, addr):
        if apndp:
            value, self.posted = self.posted, self.ap.get((self.select >> 4 & 0xF, addr), 0)
            self.rdbuff = self.posted
            return value
        if addr == 1:
            return self.ctrl
        return {0: self.idcode, 2: self.rdbuff, 3: self.rdbuff}[addr]

    def _apply_write(self, apndp, addr, value):
        if apndp:
            self.ap[(self.select >> 4 & 0xF, addr)] = value
        elif addr == 0:  # ABORT: WDERRCLR clears WDATAERR
            if value & 1 << 3:
                self.ctrl &= ~(1 << 7)
        elif addr == 1:  # CTRL/STAT: the power-up requests are acknowledged at once
            keep = self.ctrl & 1 << 7
            self.ctrl = (value & 0x50FFFF00) | keep
            self.ctrl |= value << 1 & (1 << 31 | 1 << 29)  # SYSPWRUPACK, DBGPWRUPACK
        elif addr == 2:
            self.select = value

    def _respond(self, fields):
        apndp, rnw, addr = fields
        ack = self.acks.pop(0) if self.acks else SWD_OK
        plan = [None] + [ack >> i & 1 for i in range(3)]  # turnaround, ack
        value = None
        if ack == SWD_OK and rnw:
            value = self._read(apndp, addr)
            plan += [value >> i & 1 for i in range(32)] + [swd_parity(value), None]
        elif ack == SWD_OK:
            plan += [None] + ["in"] * 33
            self.write = (apndp, addr, [])
        else:
            plan += [None]
        self.log.append((apndp, rnw, addr, ack, value))
        self.plan = plan

    def tick(self):
        clk, dio = self.bus.wire["SWCLK"], self.bus.wire["SWDIO"]
        if clk and not self.prev_clk:  # rising edge: sample, then set the next bit
            if self.plan:
                now = self.plan.pop(0)
                if now == "in":
                    apndp, addr, bits = self.write
                    bits.append(dio)
                    if len(bits) == 33:
                        value = sum(b << i for i, b in enumerate(bits[:32]))
                        if bits[32] == swd_parity(value):
                            self._apply_write(apndp, addr, value)
                        else:
                            self.ctrl |= 1 << 7
                        self.log[-1] = self.log[-1][:4] + (value,)
            else:
                bits = self.line.sample(dio)
                if bits is not None:
                    fields = _swd_request_fields(bits)
                    if fields is None:
                        self.line.state = "lockout"
                    else:
                        self._respond(fields)
            nxt = self.plan[0] if self.plan else None
            self.out["SWDIO"] = nxt if nxt in (0, 1) else None
        self.prev_clk = clk


class SwdHost(Agent):
    """A bit-banged SWD host, as CMSIS-DAP drives it: it sets SWDIO while
    SWCLK is high and lowers SWCLK, the target sampling as it rises again;
    it reads SWDIO while SWCLK is low, just before raising it. script items:
    ("raw", bytes), ("read", apndp, addr), ("write", apndp, addr, value).
    results: per read or write, (ack, value, parity_ok)."""

    def __init__(self, bus, script, half):
        super().__init__(bus)
        self.half, self.results = half, []
        self.gen = self._go(script)

    def _bit_out(self, b):
        self.out["SWDIO"] = b
        self.out["SWCLK"] = 0
        yield from _wait(self.half)
        self.out["SWCLK"] = 1
        yield from _wait(self.half)

    def _bit_in(self, got):
        self.out["SWCLK"] = 0
        yield from _wait(self.half)
        got.append(self.bus.wire["SWDIO"])
        self.out["SWCLK"] = 1
        yield from _wait(self.half)

    def _turn(self):
        yield from self._bit_out(None)

    def _go(self, script):
        self.out.update(SWCLK=1, SWDIO=None)
        yield from _wait(4 * self.half)
        for item in script:
            if item[0] == "raw":
                for byte in item[1]:
                    for i in range(8):
                        yield from self._bit_out(byte >> i & 1)
                continue
            apndp, addr = item[1], item[2]
            rnw = item[0] == "read"
            for i in range(8):
                yield from self._bit_out(swd_request(apndp, rnw, addr) >> i & 1)
            yield from self._turn()
            got = []
            for _ in range(3):
                yield from self._bit_in(got)
            ack = got[0] | got[1] << 1 | got[2] << 2
            if ack != SWD_OK:
                yield from self._turn()
                self.results.append((ack, None, None))
            elif rnw:
                data = []
                for _ in range(33):
                    yield from self._bit_in(data)
                value = sum(b << i for i, b in enumerate(data[:32]))
                yield from self._turn()
                self.results.append((ack, value, data[32] == swd_parity(value)))
            else:
                yield from self._turn()
                value = item[3]
                for i in range(32):
                    yield from self._bit_out(value >> i & 1)
                yield from self._bit_out(swd_parity(value))
                self.results.append((ack, value, True))
        self.out["SWDIO"] = None


def decode_swd(trace):
    """Return the transactions on the wire, read as SWCLK rises: dicts with
    apndp, rnw, addr, ack, and for an OK read or write the data and whether
    its parity is right."""
    bits = [prev["SWDIO"] for prev, now in zip(trace, trace[1:])
            if now["SWCLK"] and not prev["SWCLK"]]
    out, line, i = [], _SwdLine(), 0
    while i < len(bits):
        req = line.sample(bits[i])
        i += 1
        if req is None:
            continue
        fields = _swd_request_fields(req)
        if fields is None:
            line.state = "lockout"
            continue
        apndp, rnw, addr = fields
        if i + 4 > len(bits):
            break
        ack = bits[i + 1] | bits[i + 2] << 1 | bits[i + 3] << 2
        t = dict(apndp=apndp, rnw=rnw, addr=addr, ack=ack)
        i += 4
        if ack == SWD_OK:
            first = i if rnw else i + 1
            if first + 33 > len(bits):
                break
            data = bits[first:first + 33]
            t["data"] = sum(b << k for k, b in enumerate(data[:32]))
            t["parity_ok"] = data[32] == swd_parity(t["data"])
            i = first + 33 + (1 if rnw else 0)
        else:
            i += 1
        out.append(t)
    return out


# LIN (LIN 2.2A, ISO 17987): a header from the master, a break, the sync
# byte 0x55 and a protected identifier, then a response from one node, data
# and a checksum. Every byte is 8N1, least significant bit first, on one
# open-drain line with a pull-up.

LIN_SYNC = 0x55
LIN_BREAK_DETECT = 11  # bit times low after which a slave sees a break


def lin_pid(frame_id):
    """The protected identifier: the 6-bit identifier and its two parity bits."""
    b = [frame_id >> i & 1 for i in range(6)]
    p0 = b[0] ^ b[1] ^ b[2] ^ b[4]
    p1 = 1 ^ b[1] ^ b[3] ^ b[4] ^ b[5]
    return frame_id & 0x3F | p0 << 6 | p1 << 7


def lin_checksum(data, pid=None):
    """Inverted 8-bit sum with carry: over the data (classic), or over the
    protected identifier and the data (enhanced) when pid is given."""
    total = 0 if pid is None else pid
    for byte in data:
        total += byte
        if total > 0xFF:
            total -= 0xFF
    return ~total & 0xFF


class _LinNode(Agent):
    """Drives LIN with its own clock: bit is its bit time in ticks, which may
    be fractional, for clock-error tests. Reads the wire with no delay."""

    def __init__(self, bus, bit):
        super().__init__(bus)
        self.bit, self.total, self.done = bit, 0.0, 0

    def _hold(self, level, bits=1):
        self.out["LIN"] = 0 if level == 0 else None
        self.total += self.bit * bits
        ticks = round(self.total) - self.done
        self.done += ticks
        return _wait(ticks)

    def _send(self, byte):
        yield from self._hold(0)
        for i in range(8):
            yield from self._hold(byte >> i & 1)
        yield from self._hold(1)

    def _idle(self, bits):
        yield from self._hold(1, bits)

    def _read(self, timeout_bits):
        """Wait for a start bit, then read a byte at mid-bit. Returns
        (byte, stop_ok), or None if the line stays high for timeout_bits."""
        waited = 0
        while self.bus.wire["LIN"] == 1:
            if waited >= timeout_bits * self.bit:
                return None
            waited += 1
            yield
        value = 0
        for n in range(10):
            yield from _wait(round((n + 0.5) * self.bit) - round((n - 0.5) * self.bit)
                             if n else round(0.5 * self.bit))
            if 1 <= n <= 8:
                value |= self.bus.wire["LIN"] << (n - 1)
        # Back at mid stop bit: a receiver looks for the next start bit
        # from here, so a sender with a slower clock does not fall behind.
        return value, self.bus.wire["LIN"] == 1

    def _sync_clock(self):
        self.total, self.done = 0.0, 0


class LinMaster(_LinNode):
    """Sends a header for each frame and reads the response. frames: a list
    of (pid, data), where data is what the master publishes itself, its
    checksum last, or None if a slave answers; or ("cut", pid, ticks): a
    header, then a new break after ticks, inside the response. idle_bits:
    the line is left high this long after each frame."""

    def __init__(self, bus, frames, bit, idle_bits=20, break_bits=13):
        super().__init__(bus, bit)
        self.got = []   # per frame: (byte, stop bit was 1) for each byte read back
        self.gen = self._go(frames, idle_bits, break_bits)

    def _header(self, pid, break_bits):
        self._sync_clock()
        yield from self._hold(0, break_bits)
        yield from self._hold(1)          # delimiter
        yield from self._send(LIN_SYNC)
        yield from self._send(pid)

    def _go(self, frames, idle_bits, break_bits):
        yield from self._idle(4)
        for frame in frames:
            if frame[0] == "cut":
                _, pid, ticks = frame
                yield from self._header(pid, break_bits)
                self.out["LIN"] = None
                yield from _wait(ticks)
                continue                   # the next header's break cuts the response
            pid, data = frame
            yield from self._header(pid, break_bits)
            got = []
            if data is not None:
                for byte in data:
                    yield from self._send(byte)
            else:
                self.out["LIN"] = None
                while True:
                    r = yield from self._read(14)
                    if r is None:
                        break
                    got.append(r)
            self.got.append(got)
            yield from self._idle(idle_bits)
        self.out["LIN"] = None


class LinSlave(_LinNode):
    """Publishes the data for its own identifiers and subscribes to others,
    as a cluster's description file tells it. publish: {pid: bytes}, the
    data with its checksum last. subscribe: {pid: n}, the number of bytes
    to read, checksum included. gap_bits: the gap before the response and
    between its bytes. Records every header (pid) and every response it
    reads, as (pid, [(byte, stop bit was 1)])."""

    def __init__(self, bus, bit, publish=None, subscribe=None, gap_bits=0.0):
        super().__init__(bus, bit)
        self.publish, self.gap = dict(publish or {}), gap_bits
        self.subscribe = dict(subscribe or {})
        self.headers, self.got = [], []
        self.low, self.gen = 0, None

    def tick(self):
        # A break restarts the node wherever it is, as the standard asks.
        self.low = self.low + 1 if self.bus.wire["LIN"] == 0 else 0
        if self.low == round(LIN_BREAK_DETECT * self.bit):
            self.out["LIN"] = None
            self.gen = self._after_break()
        super().tick()

    def _after_break(self):
        while self.bus.wire["LIN"] == 0:   # the rest of the break
            yield
        self._sync_clock()
        sync = yield from self._read(4)
        if sync is None or sync[0] != LIN_SYNC:
            return
        r = yield from self._read(4)
        if r is None:
            return
        pid = r[0]
        self.headers.append(pid)
        if pid in self.publish:
            yield from _wait(round(0.5 * self.bit))   # the rest of the stop bit
            self._sync_clock()
            for byte in self.publish[pid]:
                if self.gap:
                    yield from self._idle(self.gap)
                yield from self._send(byte)
            self.out["LIN"] = None
        elif pid in self.subscribe:
            got = []
            self.got.append((pid, got))
            for _ in range(self.subscribe[pid]):
                r = yield from self._read(14)
                if r is None:
                    break
                got.append(r)


def decode_lin(trace, bit):
    """Frames from the wire alone. A low run of 11 bit times or more is a
    break; the bytes after it, up to the next break, are the sync byte, the
    protected identifier and the response."""
    line = [t["LIN"] for t in trace]
    runs, start = [], 0
    for i in range(1, len(line) + 1):
        if i == len(line) or line[i] != line[start]:
            runs.append((start, i - start, line[start]))
            start = i
    breaks = [(s, n) for s, n, v in runs if v == 0 and n >= LIN_BREAK_DETECT * bit]
    frames = []
    for k, (s, n) in enumerate(breaks):
        end = breaks[k + 1][0] if k + 1 < len(breaks) else len(line)
        body = trace[s + n:end]
        delim = next((m for t, m, v in runs if t == s + n), 0)
        data, errors = decode_uart([{"TX": t["LIN"]} for t in body], bit)
        f = dict(break_bits=n / bit, delim_bits=delim / bit, framing_errors=errors,
                 bytes=data)
        if len(data) >= 2:
            f.update(sync=data[0], pid=data[1],
                     parity_ok=data[1] == lin_pid(data[1]), response=data[2:])
            if len(data) >= 3:
                f.update(classic_ok=data[-1] == lin_checksum(data[2:-1]),
                         enhanced_ok=data[-1] == lin_checksum(data[2:-1], data[1]))
        frames.append(f)
    return frames


# PS/2 (the keyboard and mouse port): two open-drain lines, CLK and DATA,
# pulled up. The device always drives the clock. Device to host: start (0),
# 8 data bits least significant first, odd parity, stop (1), each read as
# CLK falls. Host to device: the host holds CLK low (an inhibit), pulls DATA
# low and lets CLK go; the device clocks in 8 data bits, parity and stop,
# each read as CLK rises, and answers with DATA low for an 11th clock.
# Times in ticks of 1 us.

PS2_INHIBIT = 100        # the least a host holds CLK low to ask to send
PS2_REQUEST_SEEN = 60    # a low longer than any clock half: a host's inhibit


def ps2_parity(byte):
    """The odd parity bit: the 8 data bits and it have an odd number of 1s."""
    return 1 ^ bin(byte & 0xFF).count("1") & 1


class Ps2Device(Agent):
    """A keyboard: sends the bytes queued in `send`, and answers what the host
    sends: 0xFF (reset) with 0xFA then 0xAA, anything else with 0xFA.
    half: each clock half in ticks, which may be fractional."""

    def __init__(self, bus, half=40, send=(), answer=True, ack=True):
        super().__init__(bus)
        self.half, self.answer, self.ack = half, answer, ack
        self.send, self.got, self.sent = list(send), [], []
        self.total, self.done = 0.0, 0
        self.gen = self._go()

    def _wait(self, halves):
        self.total += self.half * halves
        ticks = round(self.total) - self.done
        self.done += ticks
        return _wait(ticks)

    def _clock(self):
        """One clock pulse: low, then high. Returns DATA as CLK rises."""
        self.out["CLK"] = 0
        yield from self._wait(1)
        self.out["CLK"] = None
        yield from self._wait(1)
        return self.bus.wire["DATA"]

    def _send(self, byte):
        bits = [0] + [byte >> i & 1 for i in range(8)] + [ps2_parity(byte), 1]
        for b in bits:
            self.out["DATA"] = 0 if b == 0 else None
            yield from self._wait(0.5)          # data set while the clock is high
            self.out["CLK"] = 0
            yield from self._wait(1)
            self.out["CLK"] = None
            yield from self._wait(0.5)
        self.out["DATA"] = None
        self.sent.append(byte)

    def _receive(self):
        self.total, self.done = 0.0, 0
        bits = []
        for _ in range(10):                     # 8 data, parity, stop
            b = yield from self._clock()
            bits.append(b)
        byte = sum(b << i for i, b in enumerate(bits[:8]))
        ok = bits[8] == ps2_parity(byte) and bits[9] == 1
        if self.ack:
            self.out["DATA"] = 0                # the ACK
        yield from self._clock()
        self.out["DATA"] = None
        self.got.append((byte, ok))
        if self.answer and ok:
            self.send += [0xFA, 0xAA] if byte == 0xFF else [0xFA]

    def _go(self):
        high = 0
        while True:
            if self.bus.wire["CLK"] == 0:
                # The host holds the clock: wait for it to let go, then see
                # whether it asks to send.
                while self.bus.wire["CLK"] == 0:
                    yield
                high = 0
                if self.bus.wire["DATA"] == 0:
                    yield from _wait(round(self.half / 2))
                    yield from self._receive()
                continue
            high += 1
            if self.send and high >= 50:        # the bus has been idle 50 us
                self.total, self.done = 0.0, 0
                yield from self._send(self.send.pop(0))
                high = 0
                continue
            yield


class Ps2Host(Agent):
    """Reads the device's frames and sends the bytes queued in `send`, each
    with its own parity unless `bad_parity`. Records each byte received with
    whether its parity and framing were right, and each ACK."""

    def __init__(self, bus, send=(), gap=200):
        super().__init__(bus)
        self.send, self.gap = list(send), gap
        self.got, self.acks = [], []
        self.gen = self._go()

    def _fall(self):
        """Wait for CLK to fall, then return DATA."""
        while self.bus.wire["CLK"] == 1:
            yield
        return self.bus.wire["DATA"]

    def _rise(self):
        while self.bus.wire["CLK"] == 0:
            yield
        return self.bus.wire["DATA"]

    def _go(self):
        quiet = 0
        while True:
            if self.bus.wire["CLK"] == 0:        # the device starts a frame
                bits = [self.bus.wire["DATA"]]
                for _ in range(10):
                    yield from self._rise()
                    b = yield from self._fall()
                    bits.append(b)
                byte = sum(b << i for i, b in enumerate(bits[1:9]))
                self.got.append((byte, bits[0] == 0 and bits[9] == ps2_parity(byte)
                                 and bits[10] == 1))
                yield from self._rise()
                quiet = 0
                continue
            quiet += 1
            if self.send and quiet >= self.gap:
                byte = self.send.pop(0)
                self.out["CLK"] = 0             # inhibit, then ask to send
                yield from _wait(PS2_INHIBIT + 10)
                self.out["DATA"] = 0
                yield from _wait(5)
                self.out["CLK"] = None
                while self.bus.wire["CLK"] == 0:   # its own hold, letting go
                    yield
                for b in [byte >> i & 1 for i in range(8)] + [ps2_parity(byte), 1]:
                    yield from self._fall()
                    yield from _wait(5)
                    self.out["DATA"] = 0 if b == 0 else None
                    yield from self._rise()
                yield from self._fall()
                ack = yield from self._rise()
                self.acks.append(ack == 0)
                while self.bus.wire["DATA"] == 0:
                    yield
                quiet = 0
                continue
            yield


def decode_ps2(trace):
    """Frames from the two wires alone. A CLK low longer than any clock half
    is a host's inhibit: if DATA is low when CLK rises, a host-to-device
    frame follows, read as CLK rises, with the device's ACK on the 11th
    rising edge. Any other CLK fall starts a device-to-host frame, read as
    CLK falls. Each frame lists its clock halves, for the timing rules."""
    clk = [t["CLK"] for t in trace]
    dat = [t["DATA"] for t in trace]
    n, i, frames = len(trace), 1, []

    def edges(start, rising):
        """Ticks of the next CLK edges of one kind from start on."""
        k = start
        while k < n:
            if k > 0 and clk[k - 1] != clk[k] and clk[k] == (1 if rising else 0):
                yield k
            k += 1

    def runs(a, b):
        out, k = [], a
        while k < b:
            j = k
            while j < b and clk[j] == clk[k]:
                j += 1
            out.append(j - k)
            k = j
        return out

    while i < n:
        if not (clk[i - 1] == 1 and clk[i] == 0):
            i += 1
            continue
        j = i
        while j < n and clk[j] == 0:
            j += 1
        if j - i >= PS2_REQUEST_SEEN:
            if j < n and dat[j] == 0:
                ticks = list(zip(range(11), edges(j + 1, True)))
                if len(ticks) < 11:
                    break
                bits = [dat[k] for _, k in ticks]
                byte = sum(b << m for m, b in enumerate(bits[:8]))
                end = ticks[-1][1]
                frames.append(dict(dir="h2d", inhibit=j - i, byte=byte,
                                   parity_ok=bits[8] == ps2_parity(byte), stop=bits[9],
                                   ack=bits[10] == 0, halves=runs(j, end)))
                i = end + 1
            else:
                frames.append(dict(dir="inhibit", inhibit=j - i))
                i = j
            continue
        falls = [i] + [k for _, k in zip(range(10), edges(i + 1, False))]
        if len(falls) < 11:
            break
        bits = [dat[k] for k in falls]
        byte = sum(b << m for m, b in enumerate(bits[1:9]))
        end = falls[-1]
        while end < n and clk[end] == 0:
            end += 1
        frames.append(dict(dir="d2h", byte=byte, start=bits[0], stop=bits[10],
                           parity_ok=bits[9] == ps2_parity(byte), halves=runs(i, end)))
        i = end
    return frames
