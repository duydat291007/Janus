# Janus

A protocol emulator ASIC for the Jane Street competition, on IHP CMOS5L through
Tiny Tapeout.

Most programmable I/O engines run a program for one side of a bus. Janus runs a
program that describes the whole conversation, and a role register selects which
participant the chip plays. The same program can act as a controller, a
peripheral, or a witness that checks the traffic without driving anything.

https://github.com/user-attachments/assets/dbed01bc-6ad9-45be-b6ee-b49972f9c84a

*Janus Live: nine protocols on one small programmable chip, each a program, running the chip's own model in the browser.*


## What is here

| Path | Contents |
|---|---|
| `src/` | The chip: `janus_chip.v` (top, FIFOs, host port) and `janus_hart.v` |
| `test/` | cocotb tests the Tiny Tapeout flow runs on RTL and gates |
| `docs/info.md` | Datasheet page, including the host port |
| `docs/ISA.md` | Instruction set reference: encodings, traps, timing rules, toolchain |
| `host/` | Host driver for a PC or a MicroPython board, with an example |
| `fpga/` | The chip on a Digilent Basys 3: top level, USB-UART bridge, build and bring-up |
| `demo/` | Janus Live (`demo/live/index.html`): the model in a browser, all nine protocols; and an older page that replays one recorded UART exchange |
| `janus.py`, `protocols.py`, `encode.py` | The model, the nine protocol programs, and the assembler |
| `test_*.py`, `reference.py` | Model tests against independent reference devices |
| `check_sync.py` | Static checker for the `sync` rule |
| `rtl/` | Working copy of the chip, plus replay, proof and planted-bug tools |
| `KILL_TEST.md` | The engineering record: rules, results and limits |

`rtl/janus_chip.v` and `rtl/janus_hart.v` are the working copies. Copy them to
`src/` after any change.

## Status

The chip as of commit f2488cb, with the `keep` flag and the host readback
frame, passed the full Tiny Tapeout flow: layout, precheck and gate-level
test. Since then the I2C and USB programs, which a host loads at run time, the
proofs and the documents have changed, and so has one thing in the chip: a hart no
longer counts a line as held while it pulls the line away itself, which the
CAN proof showed was needed. That chip was laid out locally with the same
flow, at a placement density of 40% instead of 45% so that it routes in
normal time, with clean checks and the gate-level test passing. On GitHub,
at fb666c7, it passed the full Tiny Tapeout flow: layout in 1 h 55 min,
precheck and gate-level test, and again at 0e32b0b. Since then the chip has
changed once more: a read of an empty receive queue no longer pops a byte
that arrives during the read, which the whole-chip proof found. That chip
was laid out locally with the same flow: clean DRC, antenna and LVS, setup
slack 12.79 ns and hold slack 0.110 ns, and at 3cf8db2 it passed the full
flow on GitHub. Since then the receive queue takes a hart's bytes oldest
first and flags one it has no room for, where a witness made an owner could
make it lose or reorder one; proving the hart's side of the chip proof found
it. That chip was laid out locally: clean DRC and LVS, one antenna violation
at 1.03 times the limit, setup slack 12.87 ns and hold slack 0.107 ns, and at
2c57a0c it passed the full flow on GitHub, layout in 3 h 24 min.

Janus Live, `demo/live/index.html`, runs the model in a browser: pick any of
the nine protocols, change what each hart sends, plant a fault, edit the
program, and watch the wires and every hart's instruction tick by tick. It is
a JavaScript port of `janus.py`, checked against it on every hart the tests
record: 848 harts, 5.7 million ticks, all identical
(`demo/live/check_replay.js`).

The same Verilog runs on a Digilent Basys 3 FPGA, built with open-source
tools (`fpga/basys3/build_openxc7.sh`): a PC on the board's USB-UART loads a
program, reads it back word for word, and the two harts send "Janus" to each
other over UART, inside the chip and across a real FPGA pin, with no
violations. See `fpga/README.md`.
Everything below was checked in simulation or by formal proof.

- UART, SPI, I2C, 1-Wire, CAN base frames and USB OUT transactions run end to
  end through the host port, and 1-Wire also at real 1 us timing using the
  prescaler.
- The Verilog matches the Python model tick for tick, and clock for clock with
  the prescaler set. It matches on the test programs and on 32,000 random
  programs against random wires. Each hart is also replayed again after a
  restart. The random programs reach every line of the hart the tests reach,
  and every line that can be reached. Of 497 simple bugs planted in the hart,
  the tests and random programs together catch 459. Each of the 38 left goes
  through a formal equivalence check against the real hart: 34 are proven
  unable to change any output the chip reads, for all time, and 4 are shown,
  with a trace, to differ only in ways the replays never exercise. The host
  adds to the queue mid-run in the replay too, as it can on the chip.
- All nine protocol programs are proven whole, each in all three roles at once:
  a sender or controller, a receiver or target, and a witness. Each proof
  runs the program word for word on three real harts. 1-Wire is also proven
  at its real 1 us timing, with the prescaler set by the program itself.
- UART was the first proven whole. An
  unbounded proof runs the program word for word on three real harts, a
  sender, a receiver and a witness, for any bit time from 8 ticks, any bytes
  arriving at any time, any load address, and a line that reads anything
  while undriven. Every byte the receiver stores is the byte the sender took,
  the witness logs the same byte on the same tick, none is lost or invented,
  nothing is flagged, and a monitor that sees only the wire reads exact 8N1
  frames. Writing it exposed a start-up bug in the
  program, now fixed: on a pin that read low before the first frame, the
  sender could emit a byte nobody queued.
- A second protocol is proven whole, in all three roles at once: SPI,
  controller, target and witness, in all four modes, for any half period from 8
  ticks. It covers what UART does not use: clocked bits, two data lines at
  once, gapless byte streams and a trap. Each side stores the byte the other
  sent, the witness logs both bytes of every slot, and a monitor that knows
  only the textbook rules for the mode reads the same bytes off the wires, and
  no byte leaves either queue unsent.
- A third protocol is proven whole, in all three roles at once: 1-Wire,
  controller, target and witness, at its real timing. It covers what the other
  two do not use: an open-drain line both sides pull low, traps on how long the
  line is held, a loop counter, and a stretch where the two harts are out of
  step and a trap brings them back. The target stores the byte written, the
  controller stores each byte read, the witness logs every byte, and a monitor
  that knows only the textbook rules sees a reset of at least 480 ticks, a
  presence pulse in its window and those same bytes. Building it exposed a bug,
  now fixed: a second transaction cleared the target's queue.
- A fourth protocol is proven whole, in all three roles at once: I2C,
  controller, target and witness, for any half period from 8 ticks and any
  target address. It covers what the others do not use: START and STOP traps
  that fire on one line's edge while the other is high, an address match after
  which a target that was not addressed steps aside, branches on the R/W bit
  and on ACK or NACK, a choice on the controller's queue between data, STOP and
  RESTART, and clocked bits on open-drain lines. The target stores the address
  and every byte written, the controller every byte read, the witness drives
  nothing and logs every byte of every transaction on the same ticks, and a
  monitor that knows only the textbook rules reads the same bytes and
  acknowledges and checks the timing: SCL low and high, data setup and hold,
  START setup and hold, STOP setup, and bus free time. Building it exposed a
  timing bug, now fixed: the next START could come 4 ticks after a STOP,
  whatever the clock rate.
- A fifth protocol is proven whole, in all three roles at once: CAN, a sender,
  a receiver or none, and a witness, for any bit time from 11 ticks. It covers
  what the others do not use: a claim that picks the role by whether a frame is
  queued, bit stuffing sent and checked, a CRC computed as the bits go and
  checked by the receiver, a loop counted by a received length,
  resynchronisation, the receiver's ACK inside the sender's frame, and a hold
  trap back to `idle`. Each hart stores every field the sender took, the
  witness drives nothing and logs the same fields on the same ticks, and a
  monitor that knows only the textbook rules for a base data frame reads the
  same fields, correct stuffing and CRC, and bits of exactly the bit time.
  Every hart counts each frame nobody acknowledged, and nothing else. Building
  it exposed a bug in the hart, now fixed: the hold trap could fire just after
  a start of frame went out, and both harts then received a phantom frame.
  Arbitration is proven too, with both queues free and for any bit time from 12
  ticks: whichever hart starts first, by up to 4 ticks, the frame with the
  smaller identifier wins, only the loser loses and drops its frame, both harts
  store the winner's fields, and the witness logs them. At 11 ticks the earlier
  sender can read the later one's start of frame as its first identifier bit.
- A sixth protocol is proven whole, in all three roles at once: low-speed USB,
  a host, a device or none, and a witness, for any bit time from 11 ticks. It
  covers what the others do not use: the complementary pin pair, NRZI, stuffing
  of ones only, a CRC16 the host computes and sends on RESTART, end-of-packet
  break bits and the listener's jump on one, a packet type read from its PID
  into the counter, and the turnaround in which the device answers. A monitor
  that knows only the textbook rules for a low-speed packet reads SYNC, the
  bytes the host took, correct stuffing and CRC16, two bit times of SE0, and at
  least two bit times between packets. No one drives the bus from two bit times
  after a packet until the next one. The device answers each data packet
  exactly when its CRC16 checks, stores every byte, and the host stores the
  ACK. The witness drives nothing and logs the same bytes on the same ticks.
  Every hart counts each bad CRC16 and, when no device is there, each handshake
  that has not come after 18 bit times, and nothing else. Nothing is assumed
  about what the host queues or when. Building it exposed three faults in the
  program, now fixed: the device counted packets to find the data packet, so on
  one tick a hold-trap timeout split host and device; after the ACK the host's
  next packet could follow after a little over one bit time, where the USB 2.0
  specification asks for two; and the host gave up on a handshake after 17 bit
  times, not 18. The device now tells a data packet by its PID, still within 48
  instructions.
- A seventh protocol is proven whole, in all three roles at once: SWD, ARM's
  two-wire debug port, a host, a target and a witness, for any half period from
  7 ticks, any load address and any bytes queued at any time. It covers what
  the others do not use: a program with no role-dependent instruction, since
  every party reads each host byte off the wire and treats it as a request only
  when its start and stop bits say so; a turnaround in which the data line
  changes hands; and a data phase whose direction comes from the request's RnW
  bit. The target and the witness take the host's path, every branch the same
  way, each bit is driven by its owner alone and read by all three as sent, a
  monitor reads each bit as SWCLK rises with SWDIO steady across the edge, and
  every transaction is as long as the specification says. Every hart counts a
  violation exactly for an acknowledgement that starts with 1 and is not OK,
  which is what the pull-up gives when no target answers. Building it showed
  SWDIO had to be open-drain: as push-pull, the two sides overlapped for 2
  ticks at every handover. It is 48 instructions. The Janus target answers each
  request from its queue, as a script, does not check a request's parity, and
  has not debugged a real chip.
- Another unbounded proof covers timed bits, `sync`, stuffing, CRC, NRZI,
  the pin pair and break bits for every program in that subset: the two harts
  stay in step, the listener reads what the owner sent, and neither counts a
  violation the other does not. It does not cover the jump on a break, `set`,
  clocked bits, traps, `claim`, `choice`, `match`, arbitration, resync or
  witnesses.
- For bring-up, the host can read where each hart stands: its program
  counter, role, state and current instruction, captured on one tick. Through
  a stopped hart it can also read the program memory back.
- CAN has no error frames or automatic retransmission, so it must not be used on
  a shared CAN bus.
- Low-speed USB was a hold-out test. It failed on the frozen instruction set and
  passes after four general additions: a complementary pin pair, NRZI, stuffing
  of ones only, and a CRC start value and residual. The program covers one OUT
  transaction at the packet layer and needs a 24 MHz clock. The chip computes,
  sends and checks the data packet's CRC16; the token's CRC5 comes from the
  host and is not checked. The program is at both limits set for it: 48
  instructions and 3 role-dependent ones. It has no address
  filter, no IN transfers and no enumeration, and it has run in simulation only.
  The record is in `KILL_TEST.md`.
- LIN, the single-wire bus cars use, was an eighth hold-out, and the first set
  on the chip as it stands: with the design frozen for tapeout there was no
  stage 2 to fall back on. It passes every case fixed in advance, against an
  independent reference master and slave: frames of 1 to 8 bytes, a master
  node with its own slave task on one chip, a header nobody answers (flagged
  by every node), a break that cuts a response, and clocks 0.5% and 1.5% off,
  at 19.2, 10.4 and 9.6 kbit/s through the prescaler. It is 30 instructions
  with 2 role-dependent, and its 33 recorded harts match the Verilog tick for
  tick. The host computes the checksum and the identifier's parity bits.
  It is proven whole too, in all three roles at once, for any bit time from 9
  ticks and any slave address. A monitor that knows only LIN's framing reads
  a break of at least 13 bit times, a delimiter, then the sync byte, the
  master's identifier and the slave's bytes, every bit exactly one bit time.
  The slave stores each identifier and answers only its own, the master
  stores every byte, and every hart counts a violation exactly when a frame
  ends with no response.
- PS/2, the keyboard and mouse port, was a ninth hold-out on the frozen chip:
  the device drives the clock in both directions, and either side may start
  a byte. It passes every case fixed in advance, against an independent
  reference keyboard and host: both directions, a reset answered with 0xFA
  0xAA, both sides at once (the host wins), keyboards at 10 and 16.7 kHz,
  and a missing ACK flagged. It is 45 instructions with 2 role-dependent,
  and its 22 recorded harts match the Verilog tick for tick. The host
  computes and checks the parity bit. It is proven whole too, in all three
  roles at once, for any load address and any bytes queued at any time. A
  monitor that knows only PS/2's framing reads every frame both ways: start,
  byte, parity and stop bits, an inhibit of over 100 us before each host
  frame, the device's ACK, and every clock half 30 to 50 us. Each side
  stores the byte and parity bit the other took. The proof also shows the two
  sides never collide: both poll loops take exactly 18 us, so whichever
  starts first is always seen by the other in time.
- The chip around the harts is proven as well: the host port, program memory,
  hart registers, both queues, pin rotation and outputs, for any hart
  behaviour and a host that keeps the datasheet's timing. A monitor that
  knows only SPI mode 0 and the frame formats checks every bit the chip
  sends back. Building it found a bug, now fixed: a read of an empty receive
  queue could pop a byte that arrived during the read, and the host never
  saw it. The proof first assumed one rule of the hart; proving that rule on
  the real hart showed it false, and a second bug behind it: a witness that a
  program makes an owner can hand over two bytes a tick, and the chip lost or
  reordered one without a sign. The chip now keeps them in order and flags a
  byte it has no room for, so the proof assumes nothing of what the harts do
  except that their program-counter outputs agree, proven on the real hart.
- The netlist the layout ends with is proven equivalent to the Verilog, tick
  for tick from reset, for any inputs. LVS shows the layout is that netlist,
  so every proof here holds for what is fabricated, down to the cells, whose
  functions come from the library. Where the Verilog reads an undefined CRC
  bit (a width of 0 or over 16), the netlist reads bit (width - 1) mod 16.
- Any hart can be an adversary that sends one chosen bit wrong. Sweeping that
  over every bit of a CAN frame and a USB transaction found three bugs, now
  fixed, and shows what the other harts catch: every CAN fault, and every USB
  fault in the data and CRC16, but not faults in a USB token or PID.

## Running the checks

The model tests need only Python:

```
python test_janus.py
python test_onewire.py
python test_can.py
python test_usb.py
python test_swd.py
python test_lin.py
python test_ps2.py
python test_adversary.py
python check_sync.py
```

The rest need the OSS CAD Suite. `rtl/setup_tools.sh` installs it under `$HOME`
and fetches the cell library. Then, from `rtl/`:

```
bash chip.sh test
bash run.sh replay
bash div_replay.sh
bash fuzz_run.sh 4000 1   # random programs nobody wrote, model against Verilog
bash coverage.sh          # which lines of the hart the two replays reach
python3 mutate_auto.py    # 499 bugs planted mechanically, and who catches them
python3 equiv_hart.py     # the 38 nobody catches: 34 proven harmless, 4 shown to differ
bash prove_ind.sh d4
bash prove_uart.sh
bash prove_spi.sh
bash prove_onewire.sh
bash prove_onewire_div.sh   # 1-Wire at real timing: `mode div=24` in front
bash prove_i2c.sh
bash prove_can.sh
bash prove_can_arb.sh
bash prove_usb.sh
bash prove_swd.sh
bash prove_lin.sh
bash prove_ps2.sh
bash prove_prescale.sh  # any prescaler only slows a hart down
bash prove_chip_ind.sh  # the chip around the harts
bash sim_chip_ind.sh    # its harness, with a random host and random harts
bash prove_hart_seams.sh        # the one rule it takes from the real hart
bash prove_hart_seams.sh lane   # the rule it no longer takes (expect FAIL)
bash equiv_netlist.sh NETLIST   # a layout's netlist against the Verilog
bash mutate_equiv.sh            # then planted bugs in that netlist
bash sim_uart.sh        # the UART proof's harness, simulated on random inputs
bash final_check.sh     # every planted-bug set and proof task
bash chip.sh synth
```

The cocotb tests run from `test/` with `make`, and drive the chip through the
same host driver a microcontroller uses.

GitHub runs the model tests, the replay, 2,000 random programs with a new
seed each time, and the chip scenarios on every push
(`.github/workflows/verify.yaml`), next to the Tiny Tapeout build.
