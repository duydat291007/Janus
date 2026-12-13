"""Nine protocols, each written once as a whole-protocol program."""
from janus import (ALL, INIT1, ONES, OPEN_DRAIN, PUSH_PULL, RESTART, STOP, Prog,
                   WITNESS, crc_send_mask)

A, B = "A", "B"  # UART sender and receiver
C, T = "C", "T"  # controller and target
S, R = "S", "R"  # CAN sender and receiver
H, D = "A", "B"  # USB host and device


def uart(bit):
    p = Prog("uart", {"TX": PUSH_PULL})
    p.set("TX", A, 1)
    # One bit time of idle before the first frame. A pin shows a level two
    # ticks after it is driven, so without this the first claim could read
    # the level from before the set, and a receiver would start without
    # having seen the line high.
    p.step("TX", A, 1, bit, free=True)
    p.label("idle")
    p.claim(A, "TX")
    p.load(A)
    p.step("TX", A, 0, bit, sync=True)  # start bit
    p.bits("TX", A, 8, dwell=bit)
    p.store(B)
    p.step("TX", A, 1, bit)  # stop bit
    p.jump("idle")
    return p


def spi(half, cpol=0, cpha=0):
    p = Prog("spi", {"CS": PUSH_PULL, "SCK": PUSH_PULL,
                     "MOSI": PUSH_PULL, "MISO": PUSH_PULL})
    p.trap(edge=("CS", 1), goto="idle")
    p.mode(msb=True, clk="SCK", clk_owner=C, cpol=cpol, cpha=cpha,
           lane2=("MISO", T))
    p.set("CS", C, 1)
    p.set("SCK", C, cpol)
    p.label("idle")
    p.set("MISO", ALL, None)
    p.claim(C, "CS")
    p.step("CS", C, 0, half, sync=True)
    p.load(C)
    # The target keeps each byte queued until its last bit is out. It takes
    # the next byte as one ends, before it knows the controller goes on; if
    # CS rises instead, the byte stays queued for the next transfer.
    p.load(T, keep=True)
    p.clocked("MOSI", C, 8, half, stream=True, keep=True)
    p.step("CS", C, 1, half)  # the CS trap returns everyone to idle
    p.jump("idle")
    return p


def i2c(half):
    p = Prog("i2c", {"SCL": OPEN_DRAIN, "SDA": OPEN_DRAIN})
    p.trap(edge=("SDA", 1), level=("SCL", 1), goto="idle")  # STOP
    p.trap(edge=("SDA", 0), level=("SCL", 1), goto="addr")  # (re)START

    def byte(owner, receiver):
        p.clocked("SDA", owner, 8, half)
        p.store(receiver)

    def ack(owner):
        p.clocked("SDA", owner, 1, half)
        p.branch("last1", "stop")  # NACK: everyone saw it, everyone stops

    p.mode(msb=True, clk="SCL", clk_owner=C)
    p.label("idle")
    # Bus free time: the next START comes at least a half period after a STOP.
    p.step("SDA", C, 1, half)
    p.claim(C, "SDA")
    p.step("SDA", C, 0, half, sync=True)  # the START trap fires for everyone

    p.label("hang")
    p.jump("hang")

    p.label("addr")
    p.step("SDA", C, 0, half)  # hold time; the START trap aligned everyone
    p.step("SCL", C, 0, half, sync=True)
    p.load(C)
    byte(C, T)
    p.match(T, shift=1)
    p.load(T, imm=0x00)
    p.branch("last1", "read_ack")  # R/W bit is the last bit everyone sampled

    ack(T)
    p.label("write_byte")
    p.choice(C, [None, STOP], "stop")
    p.choice(C, [RESTART], "restart")
    p.load(C)
    byte(C, T)
    p.load(T, imm=0x00)
    ack(T)
    p.jump("write_byte")

    p.label("read_ack")
    ack(T)
    p.label("read_byte")
    p.load(T)
    byte(T, C)
    p.load(C)  # the controller's queue holds its ACK or NACK for each byte
    ack(C)
    p.jump("read_byte")

    p.label("restart")
    p.step("SDA", C, 1, half)
    p.step("SCL", C, 1, half)
    p.step("SDA", C, 0, half)  # the START trap fires
    p.jump("hang")

    p.label("stop")
    p.step("SDA", C, 0, half)  # SDA may already be low, so nothing to sync on
    p.step("SCL", C, 1, half, sync=True)
    p.step("SDA", C, 1, half, sync=True)  # the STOP trap fires
    p.jump("hang")
    return p


def onewire(div=0):
    """One tick is one microsecond. With a 25 MHz clock, div=24 makes it so:
    the prescaler stretches each tick to div+1 clocks. The model counts in
    ticks, so div changes nothing here; it only sets the chip's clock rate."""
    p = Prog("onewire", {"DQ": OPEN_DRAIN})
    if div:
        p.mode(div=div)
    # 1-Wire has no arbitration. Without this, a target that is sending a 1
    # when the controller starts the next reset would count as having lost
    # the bus: its role, its queue and the lost flag would all change.
    p.mode(lose_to=None)
    p.hold_trap("DQ", 0, 130, "suspect")  # longer than any legal slot
    p.hold_trap("DQ", 0, 300, "reset")

    p.label("idle")
    p.claim(C, "DQ")
    p.step("DQ", C, 0, 320, sync=True)  # the width traps take everyone onward

    p.label("hang")
    p.jump("hang")

    # The timings sit inside the standard's limits with room on both sides,
    # so a tick may run a few percent long or short. On the wire: a reset of
    # 522 ticks (480 at least), presence from 30 to 110 ticks after it ends
    # (start 15 to 60, last 60 to 240), the controller reading it at 70, and
    # 520 ticks high before the first slot (480 at least). Read slots are 70
    # apart. The write slot keeps the usual 60 low and 10 high for a 0: the
    # target waits out the same steps, and with a longer 0 it would not be
    # ready for the next slot of a master that runs them 70 apart.
    p.label("suspect")
    p.step("DQ", C, 0, 200)  # still low here unless the pulse was illegal
    p.step("DQ", C, 1, 2, free=True)  # reached only after an illegal pulse ended
    p.jump("idle")

    p.label("reset")
    p.step("DQ", C, 0, 220)  # rest of the reset; the width trap aligned everyone
    p.step("DQ", C, 1, 30, sync=True)
    p.load(T, imm=0x00)
    p.bits("DQ", T, dwell=80)  # presence pulse
    p.store(C)
    p.step("DQ", C, 1, 410)  # no device means the line never went low

    p.load(C)
    p.counter(8)
    p.label("write_slot")
    p.step("DQ", C, 0, 6, sync=True)
    p.bits("DQ", C, dwell=54)
    p.step("DQ", C, 1, 10, free=True)  # recovery; a reset may be starting
    p.loop("write_slot")
    p.store(T)

    p.label("read_byte")
    p.choice(C, [None], "idle")
    p.load(C)
    # The target loads before it knows a read slot is coming. If a reset
    # comes instead, its byte stays queued for the next transaction.
    p.load(T, keep=True)
    p.counter(8)
    p.label("read_slot")
    p.step("DQ", C, 0, 6, sync=True)
    p.bits("DQ", T, dwell=18)
    p.step("DQ", C, 1, 46, free=True)  # recovery; a reset may be starting
    p.loop("read_slot")
    p.store(C)
    p.jump("read_byte")
    return p


def swd(half):
    """ARM Serial Wire Debug, the host (C) clocking a target (T).

    The host's queue holds whole bytes, sent least significant bit first.
    Every party reads each byte off the wire and treats it as a request if
    its start bit is 1 and its stop bit 0; anything else, such as a line
    reset (0xFF bytes), the JTAG-to-SWD sequence (0x9E 0xE7) or idle cycles
    (0x00), is clocked out and dropped, so no instruction depends on the
    role. The host must not send other bytes of that form. The host
    computes the request's parity bit, and the parity of the data it
    writes, as the last byte of a write.
    After a request the target drives a turnaround and its 3-bit
    acknowledgement from one queue byte: bit 0 the turnaround, bits 3:1 the
    acknowledgement (OK 1, WAIT 2, FAULT 4), bit 4 the next turnaround. On
    OK the data phase follows: 4 bytes and a parity bit from the target on
    a read, or a turnaround and 4 bytes and a parity bit from the host on a
    write. SWDIO is open-drain: a 1 lets the line go to its pull-up. A
    hart sees a clock edge two ticks after it happens, so a push-pull
    SWDIO would be driven by both sides for two ticks at each handover;
    open-drain, the side handing over is only releasing it. The host never
    drives in a turnaround, so a real target that starts or stops driving
    inside one meets no contention. The Janus target owns the turnarounds
    and releases the line in them, from the rest of its bytes, which must
    hold 1 there: the acknowledgement byte's bit 4, or after a read the
    parity byte's bit 1.
    The host's queue receives the acknowledgement (in bits 7:5) and the
    data and parity of each read; the target's, each write's. An
    acknowledgement whose first bit is 1 but that is not OK (0b011, 0b101,
    or 0b111, what the pull-up gives when no target answers) counts a
    violation in every hart, the witness included; 0b000 and 0b110 do not.
    """
    p = Prog("swd", {"SWCLK": PUSH_PULL, "SWDIO": OPEN_DRAIN})
    # Data changes after the clock falls and is sampled as it rises, and
    # SWCLK idles high, so a target waiting for a byte sees it fall.
    # Until the host first drives it, SWCLK rests at the pull-up's level.
    p.mode(clk="SWCLK", clk_owner=C, cpol=1, cpha=1)
    p.label("idle")
    p.claim(C, "SWCLK")  # the host waits for a byte, the rest for SWCLK to fall
    p.load(C)
    p.clocked("SWDIO", C, 8, half)
    p.counter(mask=0x41, cap=0x41)  # start and stop bits: a request has 0x01
    p.branch("count0", "idle")
    p.branch("loop", "idle")  # 0x40 and 0x41 count down without reaching 0
    p.counter(mask=0x04, cap=0x04)  # RnW: 0 for a write
    p.load(T)
    p.clocked("SWDIO", T, 1, half)  # turnaround
    p.clocked("SWDIO", T, 1, half)  # acknowledgement, OK is 1, 0, 0
    p.branch("last0", "nak2")
    p.clocked("SWDIO", T, 1, half)
    p.branch("last1", "nak1")
    p.clocked("SWDIO", T, 1, half)
    p.branch("last1", "nak0")
    p.store(C)
    p.branch("count0", "write")

    p.counter(4)  # read: 4 bytes and the parity bit from the target
    p.label("read")
    p.load(T)
    p.clocked("SWDIO", T, 8, half)
    p.store(C)
    p.loop("read")
    p.load(T)
    p.clocked("SWDIO", T, 1, half)
    p.store(C)
    p.jump("turn")

    p.label("write")  # a turnaround, then 4 bytes and the parity bit from the host
    p.clocked("SWDIO", T, 1, half)
    p.counter(4)
    p.label("wbyte")
    p.load(C)
    p.clocked("SWDIO", C, 8, half)
    p.store(T)
    p.loop("wbyte")
    p.load(C)
    p.clocked("SWDIO", C, 1, half)
    p.store(T)
    p.jump("idle")

    p.label("nak1")  # 0b?11: never a valid acknowledgement
    p.clocked("SWDIO", T, 1, half)
    p.label("nak0")  # 0b101: nor this
    p.mode(width=1 | INIT1)  # a restarted CRC is never the residual ...
    p.branch("crc_bad", "ack")  # ... so this always counts and jumps
    p.label("nak2")  # b0 0: WAIT, FAULT or not valid; the rest of it
    p.clocked("SWDIO", T, 1, half)
    p.clocked("SWDIO", T, 1, half)
    p.label("ack")
    p.store(C)
    p.label("turn")  # back to the host
    p.clocked("SWDIO", T, 1, half)
    p.jump("idle")
    return p


def can(bit):
    """Classic CAN base frames. Any node may send, so nodes start as S."""
    p = Prog("can", {"BUS": OPEN_DRAIN})
    p.hold_trap("BUS", 1, 20 * bit, "idle")  # bus integration after an error

    def field(n):
        p.load(S)
        p.bits("BUS", S, n, dwell=bit)
        p.store(ALL)

    p.mode(msb=True, resync="BUS", poly=0x4599, width=15, on_error="bad")
    p.label("idle")
    p.claim(S, "BUS", otherwise=R)
    p.mode(stuff=5, lose_to=R)
    p.step("BUS", S, 0, bit, sync=True)  # start of frame
    field(3)  # ID top bits
    field(8)  # ID low bits
    field(7)  # RTR, IDE, r0 and the length
    p.mode(lose_to=None)
    p.counter(mask=0xF, cap=8)
    p.branch("count0", "crc")
    p.label("data")
    field(8)
    p.loop("data")
    p.label("crc")
    p.bits("BUS", S, 15, src="crc", dwell=bit)
    p.mode(stuff=0)
    p.step("BUS", S, 1, bit)  # CRC delimiter
    p.branch("crc_bad", "crc_bad")
    p.step("BUS", R, 0, bit)  # ACK slot
    p.label("tail")
    p.bits("BUS", S, 11, src=1, dwell=bit)  # delimiter, EOF, intermission
    p.jump("idle")

    p.label("crc_bad")
    p.step("BUS", S, 1, bit)  # stay off the ACK slot
    p.jump("tail")

    p.label("bad")
    p.jump("bad")  # wait for the idle trap
    return p


def usb(bit):
    """Low-speed USB, OUT transactions: a token and a data packet from the
    host, then a handshake from the device. The host queues each packet as
    its bytes after SYNC. A packet ends with STOP, or with RESTART to have
    the chip send the CRC16 it computed first. The chip does the line code,
    the stuffing, the CRC16 and the end of packet.

    A packet is a data packet when its PID's two lowest bits, the first two
    sent, are both 1 (DATA0, DATA1, DATA2, MDATA): the counter is 1 for it
    and 0 for any other. The device answers a data packet whose CRC16
    checks with ACK. That holds whatever the time between packets: no
    timeout decides what a packet is."""
    p = Prog("usb", {"DP": PUSH_PULL, "DM": PUSH_PULL})
    # The bus held in J for 18 bit times: a handshake that is due has not
    # come (the host waits at least 18); with none due, nothing to do.
    p.hold_trap("DM", 1, 18 * bit, "tmo")

    def sync(owner):
        p.step("DM", owner, 0, bit, sync=True)  # SYNC: KJKJKJ, then KK
        p.bits("DM", owner, 6, src=0, dwell=bit)
        p.step("DM", owner, 1, bit)

    # The CRC16 of a good data packet leaves 0x800D. The coder runs on through
    # the two bits of J after the end of packet, a 0 and a 1, before the CRC
    # is checked, and they take that to 0x003E.
    p.mode(nrzi=True, pair="DP", resync="DM", poly=0x8005, width=16 | INIT1,
           resid=0x003E, xor=crc_send_mask(0x8005, 16, 0xFFFF),  # sent inverted
           on_error="end", on_break="eop2")
    # The counter is 0 on every way here.
    p.label("packet")
    p.claim(H, "DM")  # a host with nothing queued sends nothing
    p.mode(stuff=6 | ONES)  # a 0 after six 1s, with the coder restarted
    sync(H)
    p.load(H)
    # The PID, least significant bit first. After its first two bits, bit 1
    # is the last bit seen and bit 0 is just below the top of the received
    # byte: the counter takes bit 0 when bit 1 is 1.
    p.bits("DM", H, 2, dwell=bit)
    p.branch("last0", "pid")
    p.counter(mask=0x40, cap=1)
    p.label("pid")
    p.bits("DM", H, 6, dwell=bit)
    p.mode(width=16 | INIT1)  # the CRC starts after the PID
    p.label("byte")
    p.store(D)  # the PID, then each byte
    p.choice(H, [STOP, None], "eop")  # an empty queue also ends the packet
    p.choice(H, [RESTART], "crc")
    p.load(H)
    p.bits("DM", H, 8, dwell=bit)
    p.jump("byte")
    p.label("crc")  # only the host comes here: listeners take these as two bytes
    p.bits("DM", H, 16, src="crc", dwell=bit)
    p.label("eop")
    p.bits("DM", H, 1, dwell=bit, brk=True)  # SE0; listeners see it and jump
    p.label("eop2")
    p.bits("DM", H, 1, dwell=bit, brk=True)
    p.step("DM", H, 0, bit)  # J, as a change from SE0
    p.step("DM", H, 1, bit)  # bus turnaround
    p.branch("count0", "end")  # not a data packet: wait for the next
    p.branch("crc_bad", "end")  # a data packet: no handshake for a bad CRC16

    p.load(D, imm=0xD2)  # ACK
    sync(D)
    p.bits("DM", D, 8, dwell=bit)
    p.store(H)
    p.bits("DM", D, 2, dwell=bit, brk=True)
    p.step("DM", D, 0, bit)  # J, as a change from SE0
    # A second bit of J, from the host: the device, listening, lets go of
    # both pins, and the host's next packet comes two bit times or more
    # after the end of packet.
    p.step("DM", H, 1, bit)
    p.label("end")  # let go of the bus, with the counter at 0
    p.set("DM", ALL, None)
    p.set("DP", ALL, None)
    p.loop("packet")  # the counter goes from 1 to 0 or stays 0: this never jumps
    p.label("tmo")
    p.branch("count0", "packet")  # no handshake due: claim again at once
    p.label("lost")  # no handshake came: every hart counts a violation
    p.mode(width=16 | INIT1)  # a restarted CRC is never the residual ...
    p.branch("crc_bad", "end")  # ... so this always counts and jumps
    return p


def lin(bit, div=0):
    """LIN frames: the master (C) sends a header, and the slave (T) whose
    identifier it is sends the response.

    The master's queue holds one protected identifier per frame, parity bits
    included, which the host computes. A header is a break, a delimiter, the
    sync byte 0x55 and that identifier. A slave stores the identifier and
    answers only if it equals its address register; any other slave becomes
    a witness for the frame and logs the response as a subscriber. The
    answering slave's queue holds the response, data then the checksum the
    host computes, ended by a STOP entry (or by an empty queue). The master
    stores each response byte. Every byte is 8N1, least significant bit
    first, on an open-drain line.

    Two hold traps frame everything. 11 bit times low is a break, which
    takes every node to the rest of the header from wherever it is, as the
    standard asks; no byte is low that long. 14 bit times high ends the
    frame: a node that was still waiting for its header or its first
    response byte counts a violation, so a header nobody answers is
    flagged. So the next header must come at least 14 bit times after the
    last byte, and a gap inside a frame must be shorter.

    bit is the bit time in ticks, at most 127, so the break fits one timed
    bit. div sets the prescaler: at 25 MHz, bit=25 with div=51 is 19.2
    kbit/s, and bit=31 with div=83 is 9.6 kbit/s."""
    p = Prog("lin", {"LIN": OPEN_DRAIN})
    if div:
        p.mode(div=div)
    # No arbitration: a master's break may pull the line under a sending
    # slave, and the slave must not lose its role or its queue to it.
    p.mode(lose_to=None)
    p.hold_trap("LIN", 0, 11 * bit, "break")
    p.hold_trap("LIN", 1, 14 * bit, "quiet")
    p.step("LIN", C, 1, bit, free=True)  # every node samples the idle line once

    p.label("idle")
    p.claim(C, "LIN")
    p.step("LIN", C, 0, 16 * bit, sync=True)  # the break trap takes everyone onward
    p.label("hang")
    p.jump("hang")

    p.label("break")
    p.step("LIN", C, 0, 2 * bit, free=True)  # 13 bit times low in all
    p.step("LIN", C, 1, bit, free=True)  # delimiter; a longer break is allowed
    p.counter(5)
    p.label("sync")  # 0x55: start, 1, 0, 1, 0, 1, 0, 1, 0, stop
    p.step("LIN", C, 0, bit, sync=True)
    p.step("LIN", C, 1, bit)
    p.loop("sync")
    p.counter(1)  # from here until the first response byte, a quiet line is an error
    p.load(C)
    p.step("LIN", C, 0, bit, sync=True)
    p.bits("LIN", C, 8, dwell=bit)
    p.store(T)
    p.step("LIN", C, 1, bit)
    p.match(T)  # a slave the identifier is not for becomes a witness

    p.label("byte")
    p.choice(T, [None, STOP], "idle")  # the response is over for the slave
    p.load(T)
    p.step("LIN", T, 0, bit, sync=True)
    p.bits("LIN", T, 8, dwell=bit)
    p.store(C)
    p.step("LIN", T, 1, bit)
    p.counter(0)
    p.jump("byte")

    p.label("quiet")  # the line has been high 14 bit times
    p.branch("count0", "idle")
    p.counter(0)
    p.mode(width=1 | INIT1)  # a restarted CRC is never the residual ...
    p.branch("crc_bad", "idle")  # ... so this always counts and jumps
    return p


def ps2(half=36, div=0):
    """PS/2, the keyboard and mouse port: a host (H) and a device (D) on two
    open-drain lines. The device drives the clock in both directions.

    One tick is one microsecond (at 25 MHz, div=24 makes it so), and half is
    each clock half, 30 to 50 us in the standard. Every byte goes with its
    parity bit, which the host computes and checks: a sender's queue holds
    each byte followed by an entry whose bit 0 is its odd parity bit, and a
    receiver stores the byte, then an entry whose bit 7 is the parity bit
    it read.

    Either side may start. `idle` is a loop of two short poll bits, about
    26 us in all, quick enough to catch any device's start bit before its
    first clock rises:
    - one on CLK, the host's: a 0 (holding the clock low) if it has a byte,
      else a 1, which lets the line go;
    - one on DATA, the device's: a 0 (its start bit) if it has a byte and
      the clock was high, else a 1. A device never starts while the host
      holds the clock, as the standard asks, so the host wins if both want
      to send.
    A hold trap on CLK low past 104 us (longer than any clock half) takes
    every node to the host's request, so the inhibit lasts more than 100
    us. DATA low takes every node to the device's frame. An ACK missing
    after a host's byte counts a violation in every node.
    half=36 keeps every clock half inside 30 to 50 us, with the
    instructions between bits."""
    p = Prog("ps2", {"CLK": OPEN_DRAIN, "DATA": OPEN_DRAIN})
    if div:
        p.mode(div=div)
    # No arbitration: a node that lets DATA go while another holds it low
    # must not lose its role or its queue.
    p.mode(lose_to=None)
    p.mode(clk="CLK", clk_owner=D, cpol=1)
    p.hold_trap("CLK", 0, 104, "request")

    p.label("idle")
    p.load(H, imm=0xFF)
    p.choice(H, [None], "host_poll")
    p.load(H, imm=0x00)  # the host has a byte: hold the clock low
    p.label("host_poll")
    p.bits("CLK", H, dwell=8)  # every node reads the clock: last
    p.load(D, imm=0xFF)
    p.choice(D, [None], "device_poll")
    p.branch("last0", "device_poll")  # the host holds the clock: wait
    p.load(D, imm=0x00)  # the device has a byte: its start bit
    p.label("device_poll")
    p.bits("DATA", D, dwell=8)
    p.branch("last0", "device_frame")
    p.jump("idle")

    # The device's frame: read as the clock falls.
    p.label("device_frame")
    p.mode(cpha=0)
    p.load(D, imm=0x00)
    p.clocked("DATA", D, 1, half)  # start bit
    p.load(D)
    p.clocked("DATA", D, 8, half)
    p.store(H)
    p.load(D)
    p.clocked("DATA", D, 1, half)  # parity bit
    p.store(H)
    p.load(D, imm=0xFF)
    p.clocked("DATA", D, 1, half)  # stop bit
    p.jump("idle")

    # The host's frame: read as the clock rises, then the device's ACK.
    p.label("request")
    p.set("DATA", D, None)  # a device that had started lets DATA go
    p.set("DATA", H, 0)  # the host's start bit
    p.step("CLK", H, 1, 10, sync=True)  # the host lets the clock go
    p.mode(cpha=1)
    p.load(H)
    p.clocked("DATA", H, 8, half)
    p.store(D)
    p.load(H)
    p.clocked("DATA", H, 1, half)  # parity bit
    p.store(D)
    p.load(H, imm=0xFF)
    p.clocked("DATA", H, 1, half)  # stop bit: the host lets DATA go
    p.load(D, imm=0x00)
    p.clocked("DATA", D, 1, half)  # the ACK
    # A device holds DATA low to the end of the ACK's clock: wait longer than
    # any clock half before looking at the lines again. The device lets go.
    p.step("DATA", D, 1, 64, free=True)
    p.branch("last0", "idle")
    p.mode(width=1 | INIT1)  # no ACK: a restarted CRC is never the residual ...
    p.branch("crc_bad", "idle")  # ... so this always counts and jumps
    return p
