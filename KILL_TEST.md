# Janus week-one kill test

Question: can UART, SPI and I2C each be written as ONE program that every
participant runs, with only a role setting changing?

These rules were fixed before the first test run.

## PASS requires all of these

1. **Same program:** controller, peripheral and witness run the identical
   program object. No per-role program variants.
2. **Real interoperability:** each Janus role works against an independent
   reference device, and its wire traffic is read correctly by an independent
   decoder. Janus talking to itself does not count on its own.
   - UART: both directions, including a sender 3% fast or slow.
   - SPI: all four modes, both roles.
   - I2C: write, read, repeated start, NACK, clock stretching, two targets on
     one bus.
3. **Few role-dependent control points:** at most 3 instructions per program
   may make control flow differ between roles (`choice`, `match`). The ISA has
   no "if role == X" instruction, so these are the only places it can happen.
4. **Small programs:** at most 48 instructions per protocol.
5. **Witness works for free:** it reports zero violations on legal traffic and
   flags injected faults, with no witness-specific code in any program.

## KILL if any of these holds

- A protocol needs per-role program variants.
- Any protocol exceeds 3 role-dependent control points.
- Any reference interoperability case cannot be made to pass.

## Hold-out test: 1-Wire

Fixed before any 1-Wire program was written. 1-Wire was not considered when
the ISA was designed: one open-drain wire, no clock, bits encoded as pulse width.

Stage 1 uses `janus.py` unchanged. PASS means rules 1, 3, 4 and 5 above, plus:

- Janus controller works against a reference target, and Janus target works
  against a reference controller. Timings follow the standard-speed values
  (reset 480, write 6/64 and 60/10, read 6/9/55, in microseconds).
- An independent decoder reads the Janus wire traffic correctly.
- No-device is detected through the presence pulse.
- A controller may reset in the middle of a read, and the target recovers.

If stage 1 fails, the failure stands as the hold-out result. Stage 2 may then
extend the ISA, but only with instructions that are not 1-Wire-specific, and
the original 29 tests must still pass.

### Hold-out result

Stage 1 FAILED, 4/7 on the frozen ISA (63 instructions, no mid-read reset, and
a glitch at the read-slot handover). Run `python test_onewire.py frozen`; the
frozen program now runs on the extended `janus.py`, and the witness test was
corrected afterwards from an illegal-looking 100 to a truly illegal 200.

Stage 2 added generic features: `counter` and `dec_jump`, `hold_trap`,
`overlap` on `bits`, and early exit from a sync step with `half`.

## Hold-out test: CAN

Fixed before any CAN program was written. Classic CAN 2.0A base frames.

Stage 1 uses `janus.py` unchanged, and the host may pre-compute stuffing and
CRC for the sender and post-process captured bits for the receiver. PASS means
rules 1, 3, 4 and 5 above, plus every case below:

- 0, 1 and 8 byte frames between Janus nodes, read by an independent decoder.
- Janus sender with a reference receiver, and reference sender with a Janus
  receiver, including the receiver driving the ACK slot.
- Worst-case stuffing (all-zero and all-one data).
- Bit-by-bit arbitration: the lower ID wins with its frame intact and the loser
  becomes a receiver, Janus against Janus and against a reference sender.
- A sender 0.5% fast or slow on a full 8-byte frame.
- A bad CRC is rejected: no ACK on the wire, and flagged.
- A stuffing violation is flagged by a witness.
- A frame nobody ACKs is flagged at the sender.

Out of scope: error-frame signalling, automatic retransmission, extended IDs,
remote frames, and the differential physical layer.

The reference CRC must reproduce the published CRC-15/CAN check value 0x059E.

If stage 1 fails, the failure stands. Stage 2 may then extend the ISA with
features that are not CAN-specific, and all earlier tests must still pass.

### Hold-out result

Stage 1 FAILED, 4/16, with the host doing stuffing and CRC. One of the four
passes only tests the reference CRC, and another passes only because the
reference sender did all the backing off. Run `python test_can.py frozen`.

Stage 2 added `claim`, `coder`, `coder_off`, `arbitrate`, `cbits`, `counter_rx`,
`branch_zero` and `branch_crc`, and an `ALL` party for `store`. It passes 16/16
with 30 instructions and 2 role-dependent points. All 6 planted bugs were
caught, and 120 random scenarios were clean at each of 8 speeds.

Known limits: `coder` stuffs runs of either polarity only, so USB and HDLC
(ones only) would need another option. A stuff bit after the last CRC bit is
my reading of the standard, and Janus and the reference share that assumption.
The model has zero propagation delay.

## Not covered by this test

- This is a behavioural Python model, not RTL. It says nothing about area.
- Input latency is an assumption (2-stage synchronizer plus 1 fetch tick).
- The "cannot desynchronize" proof is a separate later step.

## ISA consolidation targets

Fixed before the rewrite. The 24-instruction ISA is kept in `archive/isa_24`,
which also still reproduces the frozen hold-out failures.

- At most 12 distinct instructions, down from 24, plus the two trap kinds.
- One bit engine: `bits`, `step`, `xfer` and `cbits` become one shifter.
- No I2C-only instructions: `ack_more` and the READ marker are removed.
- All tests still pass: 29 + 7 + 16, with wire behaviour unchanged. Tests may
  change only where an instruction was renamed or a queue format changed.
- All 17 planted bugs are still caught.
- SPI is no slower, and the CAN stress stays clean at all 8 speeds.
- Owners update `last` like everyone else, closing the known proof risk.
- Opcode count can be gamed with wide fields, so estimated instruction width
  and program size are measured and reported as well.

### Consolidation result

All targets met: 10 instructions plus the two trap kinds; 30 + 7 + 16 tests
pass (the extra test checks that owners update `last`); all 17 planted bugs
caught; CAN stress clean at all 8 speeds.

SPI: controller and target pass at 4 ticks, the Janus pair at 5. That compares
with 4 and 5 and 5 before, using 12 seeds near the limit rather than the 40
of the original sweep.

Estimated word width only fell from 33 to 31 bits, and total program size for
the five protocols fell about 2%. Most of the merge moved options into fields
of `bits` and `mode`. Any real saving must come from sharing one engine, which
only RTL can measure.

The frozen hold-out runs now live in `archive/isa_24`. From that folder, run
`test_can.py frozen` or `test_onewire.py frozen`.

## First RTL result: one hart

`rtl/janus_hart.v` matches `janus.py` tick for tick on every Janus hart from
every test: 94 harts and 456,600 ticks, comparing pins, violation count and
received data. All 16 bugs planted in the Verilog were caught. `mode` now
writes one field per word, and the model was changed to match.

Synthesized with Yosys against `sg13g2_stdcell_typ_1p20V_25C.lib`:

- 62,000 to 68,800 um2 and 4,700 to 6,300 cells, depending on timing effort.
- 401 flip-flops, about 19,600 um2.
- Longest logic path about 12.8 ns after sizing, from ABC.

Not covered: wires, clock tree, slow corner, setup and clock-to-output time,
instruction memory, FIFOs and the host interface. OpenSTA is not in this
toolchain, so there is no signed-off timing. `sg13g2` stands in for the
competition's `sg13cmos5l`. The `div` prescaler is in the RTL but is not
exercised by the vectors, and memory is assumed to answer in the same tick.

## Formal proof tiers

Fixed before the first solver run.

Claim: for every well-formed program, two conforming harts in opposite roles on
one wire run the same instruction sequence, agree on pc, `last`, counter and
received bits at every instruction, and neither stalls forever. "Well-formed"
is a checkable rule set, and the proof must report what it had to assume.

- Tier 1: bounded, on the real Verilog, symbolic 8-word program, restricted
  subset (timed bits, load, store, branch, counter). No traps, clocked bits,
  `choice`, `claim`, stuffing or role changes.
- Tier 2: the same, adding clocked bits, then the role-dependent instructions.
- Tier 3: unbounded, by induction.

A proof counts only if a cover run shows nontrivial executions were reachable
and a planted bug makes it fail. Bounded results must state their depth. Any
failure at the original rules stands as a finding, even if the rule is then
tightened.

### Proof finding 1: a `sync` bit must change the line

Tier 1 at the original rules FAILED. The solver built a program with a `sync`
bit waiting for the level already on the wire, so the listener passes at once
and runs ahead of the owner. None of the hand-written programs do this, so no
test or replay could find it. The rule is now tightened: a `sync` bit must
change the line. It is written as a static rule in `rtl/lockstep.sv`: a single
bit that directly follows a constant of the opposite value, or goes low from
idle as the first instruction, and is never a branch target.

That static rule is stricter than necessary. `check_sync.py` shows 14 of the 16
`sync` bits in the five real programs fall outside it, although those programs
pass every test. So it is not yet a usable design rule. A rule, or a `sync`
instruction, that fits real programs is still needed.

### Formal results

Unbounded (`rtl/lockstep_ind.sv`, k-induction, proved): two real harts in
opposite roles on one ideal open-drain wire, for every program built from timed
bits without `sync`, on one pin, with constant or `tx` values, any bit count,
any `dwell` of 4 or more per instruction, plus `load`, `store`, `branch` and
`counter`:

- DATA: at each sample point the wire carries the owner's bit.
- AGREE: both harts hold the same state on every tick.
- LIVE: a bit cannot hang.
- A `dwell` of 3 fails DATA, so 4 is the proven minimum.

Evidence that it can fail: coverage reached, and all 9 planted bugs break it.
One of them, removing the long-idle fix, breaks induction rather than giving a
trace from reset.

NOT in the proved subset: `sync`, clocked bits, stuffing, CRC, traps, `claim`,
`choice`, `match`, `mode`, arbitration, witnesses, overlap, and more than two
harts. Every real program uses some of these, so no real protocol is covered.
Proof scope is the ideal wire, with no noise, skew or asynchronous inputs.

Bounded with `sync` (`rtl/lockstep.sv`): timed out with no counterexample, at
about 19 steps, which is only about two bit times. This is weak evidence.

RTL bugs found while building the proof, both fixed, with replay still passing:

- Trap registers had no reset, so a trap could fire at power-on. Added `por`.
- `now` wraps, so after more than 32,767 idle ticks an old edge looked like a
  future one and the hart could stall. Reproduced by the new long-idle test.

Final RTL: replay 98 harts, 671,000 ticks, 0 mismatches. 16 of 16 Verilog
planted bugs caught. 55 of 55 Python tests pass. About 63,500 um2.

## Sync redesign targets

Fixed before the change. The previous version is in `archive/isa_10_level_sync`.

New meaning of a `sync` bit: a listener waits for a real transition to the
constant, sets its bit edge to the detection time minus the known 2-tick input
lag, and finishes at mid-bit like any other bit. Waits and delays that did not
need synchronizing become plain timed bits.

- No new instructions.
- All 55 Python tests pass. Tests may change only if a timing they assert is
  the thing being redesigned, and any such change must be reported.
- Replay stays exact on every hart. All planted bugs are still caught.
- CAN stress clean at all 8 speeds. SPI no slower than target 4, pair 5 ticks.
- `check_sync.py` becomes a path analysis, and every `sync` bit in all five
  real programs must pass it.
- The unbounded proof includes `sync` bits with DATA, AGREE and LIVE, and passes
  the coverage and planted-bug checks. The minimum `dwell` must be reported.

### Sync redesign result

`sync` now waits for a real transition, sets its edge to detection minus the
2-tick input lag, and finishes at mid-bit. `overlap` and the sync `!oe` term
were removed. The bit-14 `free` option skips a constant check. No new
instructions. `check_sync.py` passes all 11 `sync` bits in the five programs.

Unbounded proof (`rtl/lockstep_ind.sv`) passes at minimum `dwell` 4 and fails
DATA at 3. It adds `sync`, stuffing, CRC and `mode` writes for bit order,
stuffing, polynomial and CRC width to the earlier subset. It assumes the sync
rule, and removing that rule breaks it. Proof planted bugs: 15 of 16 break it;
the survivor, removing the `armed` check, was predicted, though replay catches
it on real programs.

Final chip: 55 of 55 Python tests, Python planted bugs caught, CAN stress clean
at all 8 speeds, replay 98 harts with 0 mismatches, about 63,300 um2.

Also confirmed on the final chip: 18 of 18 Verilog planted bugs caught across
671,000 replayed ticks, and SPI at 4 ticks for controller and target and 5 for
the pair, with 40 seeds.

Proof coverage: all 8 points reached. The free-program run reached 6 before its
time limit. The two stuffed-bit points came from the `stuffcover` task, which
fixes one allowed program and reaches both at step 15. That run's free search
reached step 24 without them, for a reason not confirmed.

Still outside the proof: clocked bits, traps, `claim`, `choice`,
`match`, arbitration, resync and witnesses.

## Chip top targets

Fixed before the chip top was written.

- Standard Tiny Tapeout ports. Two harts, shared 64-word program memory, FIFOs,
  an SPI host port, and internal loopback.
- All five protocols pass end to end through the host port only: load, start,
  push data, read data, read status. Expected data comes from the Python model.
- Each scenario runs in both loopback and external-pin modes.
- Also: a witness, a program away from address 0, rotated pins, and data
  streamed through FIFOs smaller than the message.
- Hart replay stays exact and the unbounded proof still passes.
- Planted chip-level bugs must be caught.
- Report synthesized area and logic delay against 0.7 mm2 nominal. These are
  estimates until the real Tiny Tapeout flow runs.

### Chip top result

`rtl/janus_chip.v`: two harts, 64-word latch program memory, 8-entry FIFOs, an
SPI host port and internal loopback. The submission layout is in `tapeout/`.

Tests through the host port only: 40 of 40 scenarios and 406 bytes checked,
covering all five protocols in loopback and external-pin modes, plus a witness,
a relocated program, rotated pins, streaming, back-to-back queue operations and
stuck pads. Expected data comes from the Python model.

Planted chip bugs: 17 of 17 caught. The first version of these tests caught only
8 of 15, so the testbench was hardened. Hart replay: 98 harts and 671,000 ticks
exact. 18 of 18 Verilog planted bugs caught. Proof at `dwell` 4 passes, 16 of 17
proof bugs break it, and the survivor is the predicted `armed` case.

Integration bugs found and fixed: outputs raced at the clock edge, and a queue
pop reached the FIFO a tick late. Host rule added: select loopback in an earlier
frame than the run bits.

Estimate: 314,919 um2 and 25,423 cells (flop memory was 388,681 um2), 13.0 ns
longest logic path. That is about 73% of 0.43 mm2, which is 0.72 mm2 at the
template's default 60% density. The target of 24,000 cells is exceeded slightly.

Not yet done: the real Tiny Tapeout flow, so no placement, routing, clock tree,
wire delay, or signed-off timing. Latch memory has not been through that flow
and has only been simulated. `sg13g2` stands in for `sg13cmos5l`. `div` is
untested. The 6x4 tile value needs confirming. Bits with a dwell above 2,047
ticks need `div`, so real 1-Wire timing at 50 MHz depends on it.

## Shrink rules

Fixed before any cut. The 314,919 um2 version is in `archive/chip_v1`.

- A cut must not change behaviour on any test: the replay stays tick-exact, all
  chip scenarios pass, and all planted bugs are still caught.
- The unbounded proof must still pass at `dwell` 4.
- All five protocols must still fit and run.
- Any cut that loses a capability is reported as a tradeoff, with its saving.
- Target: under 260,000 um2, which is 60% of usable area at the default density.
- Compare every option with the same synthesis settings.

### Shrink result

255,481 um2 and 20,353 cells, 11.5 ns longest logic path. That is 59% of the
0.43 mm2 usable at the default density, down from 73%. Target met.

Cuts with no loss of function, 314,919 to 287,587 um2:

- Harts use 4 pins each, reached through rotation (saves 13,000 um2).
- `now`, `edge_t` and `last_fall` are 12 bits, `dwell` comes from the
  instruction, and `partial` is one flag (9,700 um2). The proof covers this.
- Program writes reuse the host port's frame registers (4,700 um2).

Cut with a tradeoff: program memory is 48 words, not 64 (32,100 um2). Every
protocol still fits alone, the largest being I2C at 42 words. Two different
large programs cannot be loaded together, such as I2C with UART or SPI with CAN.
Rejected: 4-entry FIFOs (11,300 um2) and removing rotation (3,100 um2).

Final checks: 55 of 55 Python tests, 11 of 11 sync bits, 40 of 40 chip scenarios
with 406 bytes, replay 98 harts and 671,000 ticks, 17 of 17 chip bugs, 18 of 18
hart bugs, proof passes at `dwell` 4 and fails at 3, 16 of 17 proof bugs (the
`armed` survivor as predicted), and all 8 coverage points.

A harness slip during this work: a bulk rename removed the rule excluding
clocked bits, so the proof failed. Restored; it was not a chip fault.

The local estimate still excludes the real flow. See the chip top result above.

## Repo preparation

The repo follows the Tiny Tapeout CMOS5L template, with `src/`, `test/`, `docs/`,
`info.yaml` and its GitHub Actions. The top module is
`tt_um_duydat291007_janus`. `archive/` is kept locally and is not committed.

Correction to the area figures above: the CMOS5L tools list 6x4 as a valid size,
measuring 1289.28 by 710.64 um, or 0.92 mm2, not the 0.7 mm2 nominal figure. At
60% density that is about 0.55 mm2 usable, so the chip is near 47%, not 59%, before
the flow's margins are taken off. 8x4 outlines also exist in the tools.

Found while packaging: reading past the end of a receive FIFO returned unwritten
memory, which appeared as `X` in the cocotb test. An empty FIFO now reads as 0, and
every chip scenario reads one byte past the end.

Final state: cocotb 2 of 2, Verilator lint clean with BLKSEQ and LATCH marked
intentional, 40 of 40 chip scenarios with 471 bytes, replay 98 harts, proof passes
at `dwell` 4, 18 of 18 chip bugs, 55 of 55 Python tests, 11 of 11 sync bits,
256,778 um2. The hart was not changed by this step apart from a lint comment, so
the earlier hart and proof planted-bug results still apply.

### First real flow run

The first Tiny Tapeout GDS run failed after 2 h 43 m inside `Yosys.Synthesis`.
FSM extraction tried to re-encode the hart's state register and wrote over a
million transition lines. Local synthesis had always passed `-nofsm`, a setting
that never reached the shipped sources. Reproduced locally: default synthesis on
the old sources timed out at 600 s. Fixed by marking the register
`fsm_encoding = "none"`, after which default synthesis finishes in 7 s. Lint,
cocotb, chip tests, replay and proof all pass, and area is unchanged.

`rtl/default_synth.sh` runs synthesis the default way, so the shipped sources
are tested without local workarounds.

### Second real flow run: setup timing

The second run finished every stage, passing DRC, LVS and antenna checks with no
hold violations. It failed setup at the typical corner, the only corner the flow
treats as an error: worst slack -2.96 ns at 20 ns, with 101 endpoints failing.
The slow corner was at -16.5 ns, and the fast corner passed.

The sign-off reports showed two ways into the hart's long same-tick chain:

- The fetch. Each bit of the binary `pc` steered hundreds of mux cells, so the
  read took about 8 ns before the hart saw its instruction.
- The trap configuration. `cfg` was written at the top of the clocked block and
  read by the traps in the same tick, which put the reset pin and the host
  port in front of the trap logic.

Fixes, neither of which changes what a program does:

- The hart also registers its pc as one-hot, `pc_sel`. Each fetch is then an
  AND-OR over the 48 words, and each select bit drives 32 gates. A pc past
  word 47 now fetches 0, where before it read off the end of the memory.
- `cfg` is written after the traps read it, so a write takes effect one tick
  later. The replay writes configuration only while the hart is held, the
  proof never writes it, and a host frame takes many ticks.

Local synthesis cannot see this. It has no wire or fanout model, and it put the
chip at 11.4 ns before the change. Only the real flow measures it.

Checks after the change: cocotb 2 of 2, 40 of 40 chip scenarios with 471 bytes,
replay 98 harts, 55 of 55 Python tests, 11 of 11 sync bits, proof passing at
`dwell` 4 and failing at 3 as before, all 8 coverage points, 18 of 18 hart bugs,
16 of 16 proof bugs plus the expected survivor, and 20 of 20 chip bugs. The
fetch bug was rewritten for the new read, and two more target it: a fetch that
also reads the next word, and a one-hot pc a tick late. The replay feeds the
hart its instruction directly, so only the chip tests can catch the second.
Area estimate 246,717 um2, down from 256,778: the AND-OR is smaller than the
mux tree. Default synthesis takes 6 s. Lint adds two warnings, both
intentional: the binary pc is left unconnected in the chip, and the top 16
bits of `pc_sel` are unused.

### Third real flow run: timing met

The rebuild passed every flow stage and the Tiny Tapeout precheck. Setup slack
at the typical corner is +0.52 ns, up from -2.96 ns, so the margin is thin. The
slow corner improved from -16.5 to -11.1 ns; the flow does not check it. The
run took 3 h 43 m, against 1 h 32 m before.

The gate-level test failed twice. The first time, GitHub timed out serving the
simulator download, so nothing ran. On the re-run, UART failed and I2C passed:
a status byte read back over SPI held an X.

Traced on the real netlist: the X came from one flop, bit 3 of hart 1's
transmit FIFO write pointer, which never left X after reset. Synthesis had
folded the synchronous reset into the increment logic as a choice selected by
that same bit. Both choices are 0 during reset, but a simulator cannot know
that while the select is X, so the bit stayed X. In silicon the flop holds a
real value and resets correctly, so this was a simulation-only failure. A first
guess, that unwritten FIFO memory was the source, was tested by zeroing that
memory, and it was wrong.

Fix: the FIFO pointers now reset asynchronously, through the flops' reset
pins, so no logic sits between the reset and the flop. The memory write keeps
its old condition in a separate block. Checked by synthesizing locally to the
same CMOS5L cells and running the gate-level test: the old sources show the
same stuck pointer bits, in two FIFOs, and fail; the new sources reset every
pointer and pass 2 of 2. Also: 40 of 40 chip scenarios, 20 of 20 chip bugs,
cocotb 2 of 2 on RTL, default synthesis 5 s. The hart is unchanged, so replay
and proof results still apply. Lint adds `SYNCASYNCNET`, because `por` is now
both an asynchronous and a synchronous reset; that is intended.

### Fourth real flow run: clock lowered to 25 MHz

The build with the FIFO reset fix passed every check except setup timing at
the typical corner, where 8 endpoints failed. The build before it had passed
the same corner by only +0.52 ns. At 50 MHz the design sits on the edge, so
small layout changes decide pass or fail, and each attempt takes about four
hours.

The target clock is now 25 MHz (`CLOCK_PERIOD` 40 in `src/config.json`,
`clock_hz` in `info.yaml`). No logic changed. Janus counts time in clock
ticks, so programs set `dwell` for the clock, and the model, replay, proof
and tests are unaffected. Costs: one tick is 40 ns instead of 20 ns, the
fastest protocol rates halve (SPI near 3 MHz instead of 6), and the host SCK
limit of 1/8 of the clock becomes about 3.1 MHz. The slow corner, which was
11 ns short at 50 MHz, may now pass too. Raising the clock again is future
work: the remaining slow path is the hart's same-tick chain.

### Prescaler test, and power-on reset made asynchronous

Definition fixed first: with prescaler D (`mode` field 12), a hart must match
the model exactly with every tick lasting D+1 clocks. `rtl/div_replay.sh`
replays all 98 recorded harts that way, holding each tick's inputs for D+1
clocks, and `rtl/tb_div_mode.v` checks that a program can set the prescaler.

The first run failed 87 of 98 harts at D = 1 and D = 3. The prescaler only
slowed `now`. Instructions, input sampling, clocked bits, hold traps and the
`sync` lag all still ran every clock, so a prescaled hart ran ahead of its own
timer. Any program using `div`, such as 1-Wire with its 480 us reset, would
have mixed time units in silicon. Fixed by making the prescaler a clock enable
for the whole hart: between ticks it only counts. At D = 0 every clock is a
tick, so nothing else changes. After the fix: 98 of 98 at D = 0, 1, 2, 3 and 7.
Planted prescaler bugs: 4 of 4 caught (prescaler ignored, counter steps by 2,
field 12 ignored, inputs sampled every clock), each by at least one test.
The assembler still cannot name field 12; programs set it with a raw word.

Local gate-level simulation of that change then failed: bit 0 of hart 0's
`now` never left X during reset, the same trap as the FIFO pointer. Its next
value was built as `~((~q & a) | (q & b))`, which is 0 during reset in silicon
but stays X in simulation while q is X. Rather than fix registers one at a
time, power-on reset now goes to the flops' reset pins across the chip: hart
state, the trap configuration (now six registers instead of an array), unit
registers, the program write pulse and the host port. The synchronous `rst`
that holds a hart still loads its real starting values afterwards. No
synchronous resets remain; the only flops without a reset are the FIFO
memories, which are never read before they are written. Local gate-level run:
2 of 2, and no flop left X after reset in the bits the scan could match.

Checks: replay 98, prescaler replay 98 at D = 1, 3, 7, directed prescaler test,
40 of 40 chip scenarios with 471 bytes, cocotb 2 of 2, 18 of 18 hart bugs (one
pattern retargeted for the renamed trap registers), 20 of 20 chip bugs, proof
at `dwell` 4 passes and fails at 3, 16 proof bugs plus the expected survivor,
all 8 coverage points, default synthesis 6 s. The `stuffcover` task now
finishes inside its time limit, so it reports the six points that only the
free-program task reaches as unreached; it reaches both of its own at step 15.

### Sixth real flow run: routing congestion, density lowered

The build with the prescaler fix and asynchronous reset passed every stage up
to detailed routing, then hit GitHub's six-hour job limit there. The router
started with 18,652 violations, reached 7, and spent hours on "stubborn tiles"
passes without clearing them. The passing 25 MHz build had started from the
same state (18,467 violations, placement congestion 1.05 against 1.047) and
happened to finish routing in two hours. So the design sits at the edge of
routability, and build time varies widely between runs.

The cells use about 31% of the tile, but the template placed them at 60%
density. `PL_TARGET_DENSITY_PCT` is now 45, so cells spread over more of the
tile and leave more room for wires. No logic changed. The heaviest wiring is
the program memory: 1,536 latches, each feeding both harts' fetch logic.

Result: the build at 45% density passed every job: the full flow at 25 MHz
in 2 h 50 m (detailed routing converged), the Tiny Tapeout precheck, the
gate-level test and the 3D viewer. This is the first build to pass all
checks with the prescaler fix and asynchronous reset included.

### 1-Wire at real timing

The 1-Wire program counts one tick as one microsecond. Programs can now name
the prescaler (`mode div=...`, field 12); the model accepts it and ignores it,
since a model tick is a prescaled tick. `protocols.onewire(24)` sets 1 us ticks
at 25 MHz. A new model test runs a Janus controller, target and witness at that
setting against the reference decoder: 8 of 8 1-Wire tests pass.

The replay bench now follows the hart's own ticks, so a program may set its
own prescaler, and it checks the cadence: each tick must last exactly
prescaler + 1 clocks, and the prescaler a hart ends with must match the
model's. The three real-timing harts take 437,452 clocks for 17,500 ticks:
two single-clock ticks, then 17,498 at 25 clocks. Planted bugs: a counter
stepping by 2 fails at tick 2, and an ignored field 12 fails on the final
prescaler. Two chip scenarios run the same exchange through the host port in
loopback and on the pins, 42 of 42 chip scenarios in all. They show the
transfer completes; the replay is what pins down the timing.

### Speeding up the hart without changing behaviour

At 50 MHz the clock had been limited by the hart's tick logic. Removing all
same-tick fall-through, one state per tick, would cut the hart's logic delay
only from 11.2 to 10.4 ns in local synthesis against the CMOS5L library, so
the tick semantics were not the problem. The longest path showed two false
paths instead, where synthesis chained logic that can never act in the same
tick:

- Traps changed the state the program logic then read, although the program
  logic is skipped whenever a trap fires. Traps now decide first without
  changing state, then either fire or the program runs. The last trap to fire
  sets the target, as before. 11.2 to 9.9 ns.
- After EXEC a tick runs either the clocked-bit states or the others, never
  both, but they were written in series. They are now two branches. Down to
  6.0 ns, 46% less than before, with 5% less area.

Both are behaviour-preserving: replay 101 harts with cadence checks,
prescaled replay at 1, 3 and 7, 42 chip scenarios, cocotb 2 of 2, local
gate-level 2 of 2, 18 of 18 hart bugs (one pattern retargeted), 20 of 20 chip
bugs, 16 proof bugs plus the expected survivor, proof at `dwell` 4 passes and
fails at 3, all 8 coverage points, 55 + 1 Python tests, 11 of 11 sync bits.
These are logic-only figures; the real flow adds wires and the fetch.

### 50 MHz closes; moving to 8x4 tiles and 64 words

With the faster hart, a build at 50 MHz on 6x4 tiles passed every job: the
full flow with timing, the Tiny Tapeout precheck, the gate-level test and the
viewer. The same design at 25 MHz passed too.

The organisers then confirmed 8x4 tiles as final, and the template's main
branch moved to the `ttihp27a` actions. The design now uses 8x4, the CI files
match the template, and program memory is back to 64 words, since the 48-word
cut was made only for area. A new chip scenario runs a program from word 56,
so the restored top words are used. The 48-instruction rule from the kill
test stays as a separate design rule on program size.

Checks: 32 + 8 + 16 Python tests, 44 of 44 chip scenarios with 511 bytes, 20
of 20 chip bugs, replay 101 harts, cocotb 4 of 4 on RTL and on a local
gate-level netlist with no flop left X after reset, default synthesis 6 s.
The hart did not change, so its proof and planted-bug results stand.

## Hold-out test: low-speed USB

Fixed before any USB program was written. Low-speed USB is one of the
organisers' stretch goals and was not considered when the ISA was designed.
Scope is the packet layer at 1.5 Mbit/s: a differential pair, NRZI coding,
bit stuffing after six ones, CRC5 and CRC16, and an SE0 end of packet.

Stage 1 uses `janus.py` unchanged. As for CAN, the host may pre-compute NRZI,
stuffing and CRCs for the sender and post-process captured bits for the
receiver. PASS means rules 1, 3, 4 and 5 above, plus every case below:

- A Janus host sends an OUT token and a DATA0 packet of 8 bytes; a reference
  device answers ACK. An independent decoder reads every packet: PID, address,
  endpoint, CRC5, data, CRC16 and EOP.
- A reference host to a Janus device, and Janus to Janus, the same way.
- The device answers within the turnaround window, and a Janus host that gets
  no answer reports a timeout.
- A sender whose clock is 1.5% fast or slow, on a full 8-byte data packet.
- A witness flags a bit-stuffing violation (seven ones), a bad CRC16 and a
  missing EOP, with no witness-specific code.
- D+ and D- are complementary except during SE0, and the bus idles in J.

Out of scope: enumeration, keep-alive, full speed, the electrical layer,
suspend and resume, and hubs.

Assumptions to check against the USB 2.0 specification, chapter 7, since the
sources found do not state them: a reply within 2 to 7.5 bit times, a host
timeout of 16 to 18 bit times, and a low-speed clock tolerance of 1.5%.

If stage 1 fails, the failure stands. Stage 2 may then extend the ISA with
features that are not USB-specific, and all earlier tests must still pass.

### Hold-out result, stage 1

Stage 1 FAILED at the first case. With the host pre-coding NRZI, stuffing and
CRCs, a Janus host sent an OUT token and a DATA0 packet; the reference decoder
found 0 packets, and the line was never once in state K. A timed `bits`
instruction drives one pin and `set` drives only a constant, and no
instruction branches on the bits being sent, so no program can drive D- as
the complement of data on D+. Every later case depends on a valid K state, so
none can pass either. Run `python test_usb.py`.

The reference side was checked first: CRC5 matches the published USB example
(address 0x15, endpoint 0xE gives 0x17), CRC16 matches the CRC-16/USB
catalogue check value 0xB4C8 once bit order is accounted for, and the decoder
recovers a token and an 8-byte data packet sent by the reference sender.

What stage 2 would need, all generic: a complementary pin pair, NRZI line
coding, stuffing of ones only (HDLC and USB both use it), and CRCs that start
from all ones and are sent inverted, which most serial CRCs do.

### Hold-out result, stage 2

The stage 1 failure stands. Stage 2 extends the ISA and PASSES every
pre-registered case, with all earlier tests unchanged. Run `python test_usb.py`;
`python test_usb.py frozen` still shows the stage 1 failure.

What was added, none of it named after USB:

| Addition | Where | What it does |
|---|---|---|
| `pair` | mode field 13 | Timed bits drive a second pin as the complement |
| `nrzi` | mode field 14 | A 0 is a change of level, a 1 is none |
| ones-only stuffing | bit 4 of `stuff` | Count only 1s and stuff a 0 |
| CRC start and restart | bit 5 of `width` | The CRC restarts at all ones; a `width` write restarts it |
| `resid` | mode field 15 | The CRC value `crc_bad` accepts |
| break | bit 13 of `bits`, mode field 16 `on_break` | Drive both pins low; a listener that samples a break jumps |

One planned feature was not needed and was left out: sending the CRC
inverted. The host queues the CRC bytes and the chip checks the residual.

The program (`protocols.usb`) is 46 instructions with 2 role-dependent ones:
the `choice` that ends a packet and the `on_break` jump, which only listeners
take. It is the same program for host, device and witness, and the witness has
no code of its own.

Results, 14 cases:

- Janus host to a reference device, a reference host to a Janus device, and
  Janus to Janus over 300 random payloads of 0 to 8 bytes: the independent
  decoder reads the token, the data packet and the ACK, with good PIDs, CRC5,
  CRC16 and EOPs; no violations and no bus contention.
- The device answers 2.12 bit times after the EOP. A host with no device
  counts a violation 17.19 bit times after the EOP, then runs its next
  transaction cleanly.
- A sender 1.5% fast or slow: 45 payloads at each rate, all received and
  answered, including all-ones and all-zeros data.
- The witness flags seven ones in a row, four different CRC16 errors, a
  missing EOP, an EOP inside a byte, and an EOP of one bit time. For the
  first three the device stays silent and the next good transaction is
  answered.
- The wire is only ever J, K or SE0, idles in J, and holds SE0 for exactly
  two bit times at each of the three EOPs. No bit edge is late.
- 12 of 12 bugs planted in the model or program are caught
  (`python test_usb.py mutants`).

The Verilog: 286 recorded harts replay tick for tick, 185 of them USB, and
again with the prescaler at 3 and 7. Chip
scenarios are 48 of 48 with 559 byte checks, including a USB transaction and
a USB timeout through the host port, in loopback and on the pins.
Planted bugs: 32 of 32 in the hart (14 of them in the new logic), 20 of 20 in
the chip, and 16 proof bugs plus the expected survivor. One new hart bug
survived the first run, a listener not checking a break bit; the short-EOP
case was added for it and now catches it. Three proof bugs were retargeted
to renamed lines.
The proof passes at `dwell` 4 and fails at 3 as before, for its subset, which
now explicitly excludes the new modes. It failed once on the way: a register added for NRZI was not covered
by the invariant, so the register was removed. Cost: 60 flops and 3.2% area
(274,648 to 283,565 um2 synthesized); the estimated critical path goes from
6.3 to 6.5 ns. This version has not been through the Tiny Tapeout flow yet.

Limits, stated plainly:

- The chip's queues hold 8 entries. A token and a full 8-byte data packet are
  16 entries, and one USB byte lasts 5.3 us; no way for the host port to
  refill or drain the queues that fast has been shown. The 8-byte cases pass on the model and in the hart replay, where the
  queue is not limited. Through the real queues only a transaction with an
  empty data packet fits, and that is what the chip scenarios run.
- The host supplies the CRC5 and CRC16 bytes. The chip checks CRC16 and does
  not check CRC5.
- The device does not filter by address or endpoint: it answers any good data
  packet. `match` cannot mask the endpoint bit that shares the address byte.
- Only OUT with ACK. No IN, no SETUP sequence, no data toggle, no NAK or
  STALL, no enumeration. It cannot be plugged into a PC as a working device.
- A timeout is reported as a violation count, not as a status of its own.
- After an EOP the sender drives J for two bit times; the specification asks
  for one.
- It needs a 24 MHz clock. At the 25 MHz in `info.yaml` the bit rate is 4%
  high, outside the tolerance.
- Simulation only. Pins are sampled single-ended on D-, and the pull
  resistors and voltage levels are outside the chip.
- The reference device and decoder were written for this test from the
  specification, by the same author as the chip. They are independent code,
  not an independent implementation. The three assumptions listed above are
  still unchecked against the specification text.
- The reference host idles for four bit times after reset before its first
  packet; a Janus device needs about a dozen ticks to run its set-up.
- `check_sync.py` does not cover `sync` bits under NRZI.
- The reference decoder was changed after stage 1: it hung when a trace ended
  inside a packet. No decoding rule changed.

### After stage 2: 16-entry queues

The stage 2 build passed the Tiny Tapeout flow: layout, precheck and the
gate-level test.

The first limit above is now removed. Both queues of each hart went from 8 to
16 entries, which is exactly what a token and a full 8-byte data packet need
to send (16 entries) and more than the device needs to receive (14 bytes).
Two chip scenarios run the 8-byte OUT transaction, with stuffed bits, through
the host port and the real queues, in loopback and on the pins: host with
device, and host with witness. Chip scenarios are 52 of 52 with 639 byte
checks. 20 of 20 chip planted bugs are caught, and cocotb is 4 of 4.

Cost: 294 flops and 8.9% area (283,565 to 308,867 um2 synthesized). The
queues are exactly full in that transaction, so a longer packet or a second
transaction queued early would still overflow. The hart did not change, so
its replay, proof and planted-bug results stand. This version then passed
the Tiny Tapeout flow: layout, precheck and the gate-level test.

## Adversary: a hart that sends one bit wrong

Not a hold-out test: this was built after the USB result, to attack the
design with itself. Any hart can be made an adversary through host register
11. It runs its program unchanged but drives the wrong level for one chosen
timed bit it owns, once. `test_adversary.py` sweeps that fault over every bit
a sender owns and states what the other harts must do. Clocked bits (SPI,
I2C) have no fault injection.

It found three bugs, all fixed:

1. A sender fed its CRC and its stuffer with the bit it read back, not the
   bit it meant to send. A corrupted data bit in a CAN frame therefore went
   into the sender CRC too, and every receiver accepted the wrong frame: 47 of
   82 fault positions delivered wrong data with no violation anywhere. This
   was in the hart, not in the CAN program, so noise on a real bus would have
   done the same. An owner now codes the bit it meant to send.
2. A USB host whose queue ran dry inside a packet sent 0xFF bytes for ever,
   because only a STOP entry ended a packet. An empty queue now ends it too,
   and the host waits for queued data before every packet.
3. The model let the loop counter go below 0 where the Verilog stops at 0.
   The replay caught it as 2 mismatching harts of 577. The model was wrong.

Results after the fixes:

- CAN, sender adversary: all 82 positions are flagged by the witness, no
  wrong frame is accepted, the bus goes idle and the next frame is clean.
- USB, host adversary, 139 positions: every fault in the data and CRC16 is
  flagged and never answered with ACK. An ACK always means the data bytes
  were right. The bus recovers after every position. 31 positions go
  unnoticed, all in the token or a PID byte, because the chip checks neither
  CRC5 nor the PID. That is a real gap, not a rounding error.
- USB, device adversary, 19 positions in the handshake: none leaves the host
  with a clean ACK byte and no violation.
- UART: a wrong stop bit is flagged. A wrong data bit arrives as a wrong
  byte and nothing can tell, since UART has no redundancy.
- 3 of 3 planted bugs are caught (`python test_adversary.py mutants`).

Checks: the 70 earlier model tests are unchanged. The Verilog replays 457
recorded harts tick for tick, the adversary runs among them at every sixth
position. Chip scenarios are 62 of 62 with 815 byte checks, ten of them
adversary runs through the host port.
The prescaler replay passes at 3 and 7. Planted bugs: 38 of 38 in the hart,
six of them in the new logic (one older bug retargeted to a changed line),
20 of 20 in the chip, and 16 proof bugs plus the expected survivor. The proof
passes at `dwell` 4 and fails at 3 as before; its subset excludes the
adversary, and it now covers the coder following the owner's intended bit.
Cost: 54 flops and 1.5% area (308,867 to 313,360 um2 synthesized); the
estimated critical path goes from 6.5 to 6.8 ns. This version then passed the
Tiny Tapeout flow: layout, precheck and the gate-level test. The build's
viewer page failed to publish, on a missing GitHub Pages artifact; that step
does not involve the design.

Limits: one fault per run, in timed bits only. The fault is a wrong level
for a whole bit; it cannot shift an edge, shorten a bit or add a glitch. The
recovery checks queue the next frame after the bus is idle; bytes left in a
queue by a cut-off frame are sent as bogus frames first, and are flagged.

## Review: everything read again

After the adversary, the model, the Verilog, the tests and the scripts were
read again line by line. No test was failing. Found and fixed:

1. The violation counter wrapped. It is 8 bits in the chip, and the 256th
   violation took it back to 0: the "violation seen" pin went low and a host
   read a clean count from a very bad run. A witness left watching a noisy
   bus would get there. It now stops at 255, in the Verilog and in the model.
   No test had counted that far. `test_violation_count_stops_at_255` does,
   and the replay holds the Verilog to it.
2. A queue could lose a byte without saying so. A full queue refused a push
   even in a tick that popped an entry, while the overflow flag assumed the
   pop had made room. A byte arriving in the same tick as a host read of a
   full receive queue was dropped with the flag clear. A full queue now takes
   a push in a tick that pops. The chip scenarios cannot place two events on
   one tick, so the queue has its own testbench against a plain list
   (`rtl/tb_fifo.v`, run by `chip.sh test`): 20,000 random ticks, 1,987 of
   them a push into a full queue with a pop. The old queue fails it.
3. The assembler encoded out-of-range values silently. A third edge trap
   overwrote a hold trap's word, and a constant too wide for its field ran
   into its neighbour. No shipped program did either. It now refuses.

Removed: a flop per hart that always held the opposite of another (`saved`
and `stuff_bit`); two scripts whose patterns no longer matched the source
(`rtl/variants.sh`, `rtl/area.sh`); the early instruction-width estimator
`isa_report.py`, superseded by the real encoder and wrong for six programs;
dead decoding code in `rtl/cex.py`; an unused import. `sweep.py` reported
speeds for a 50 MHz clock, as did the CAN stress run; both now use the chip's
25 MHz.

Removing the flop showed a weakness in the proof. Its planted bug "stuff bit
wrong polarity" had been caught only through that flop. With the flop gone
the two harts agreed with each other on the wrong polarity, and the proof
passed. The proof now states the property itself: a stuff bit is the opposite
of the run it follows. The replay had caught this bug all along.

The proof also gained a claim: both harts hold the same violation count at
every tick, so a listener never flags what a conforming owner sent. A new
planted bug, a listener that flags a good constant bit, breaks it.

Added: a cocotb test of the USB transaction below, which the Tiny Tapeout
flow also runs on the gate-level netlist; a GitHub workflow that runs the
model tests, the replay and the chip scenarios on every push; and the replay
and chip scripts now exit with an error when anything fails.

### The chip sends the CRC16

The stage 2 limit "the host supplies the CRC5 and CRC16 bytes" is half
removed. The chip now computes and sends the data packet's CRC16. The token's
CRC5 still comes from the host and is still not checked.

One generic addition, mode field 17, `xor`: bit k of the pattern is XORed
onto bit k of a CRC-source `bits` as it is sent. USB sends its CRC inverted,
and a plain invert flag would be wrong: a sender's CRC register follows the
bits it sends, so an inverted bit feeds back and changes the bits after it.
The assembler works out the pattern whose net effect on the wire is the
inversion (`crc_send_mask`; 0x9555 for USB's CRC16). The sender's register
then ends at the same residual, 0x800D, as every listener's, so the shared
`crc_bad` check needs no exception for the sender.

The host queues the PID and the data, then RESTART where it used to queue two
CRC bytes and STOP. The old form still works, and the 14 stage 2 cases are
unchanged and pass. The program is now 48 instructions with 3 role-dependent
ones: the new `choice` on RESTART is the third, and reordering the program's
tail saved one instruction. That is exactly at both limits of the kill test.
Nothing more fits.

Three new cases (`python test_usb.py`, 17 in all):

- The reference device and the independent decoder accept the chip's CRC16.
- Over 300 random payloads of 0 to 8 bytes, the device receives the same two
  CRC bytes the reference computes.
- The line is only ever J, K or SE0, and no bit edge is late.

The adversary sweep was repeated with the chip sending the CRC: the same 139
positions, the same 31 unnoticed in the token and the PIDs, and every fault
in the data and CRC16 flagged. A wrong data bit does not reach the CRC the
chip sends, because the coder follows the bit the owner meant to send. Both
planted bugs in the new path are caught, 14 of 14 in all
(`python test_usb.py mutants`).

A full 8-byte transaction is now 14 queue entries, not 16.

### Checks after the review

- Model: 80 tests (33, 8, 16, 17 and 6), and 34 of 34 planted bugs across
  the five model sets.
- The Verilog replays 631 recorded harts tick for tick, and again with the
  prescaler at 3 and 7.
- Chip scenarios are 66 of 66 with 895 byte checks, four of them the
  transaction with the chip's CRC16. cocotb is 5 of 5.
- Planted bugs: 41 of 41 in the hart (three new: the counter wrapping, and
  two in the CRC send pattern), 23 of 23 in the chip (three new, in the
  queue), and 17 proof bugs plus the expected survivor.
- The proof passes at `dwell` 4 and fails at 3 as before, and all eight
  covers are reached.

Two planted-bug patterns had gone stale with these edits and reported that
they did not apply. Both were retargeted and are caught.

Cost: 32 flops and 1.3% area (313,360 to 317,478 um2 synthesized); the
estimated critical path goes from 6.8 to 7.0 ns. This version then passed the
Tiny Tapeout flow: layout, precheck, the gate-level test and the viewer. The
new verify workflow passed on its first run.

### The proof reaches the USB line code

The unbounded proof used to stop at what CAN needs. Its subset now also
allows ones-only stuffing, the CRC start value, residual and send pattern,
NRZI, a complementary pair on a second pin, and break bits. It runs on the
real Verilog. Only the hart's debug outputs changed, and the synthesized chip
is the same to the cell (317,478 um2, 24,057 cells).

What it now claims as well, for every program in the subset:

- Under NRZI the listener decodes exactly the bit the owner meant, from the
  change of level.
- With a pair, the second pin carries the complement at every sample point,
  and both pins are low in a break.
- The two harts hold the same violation count, so a listener never flags a
  conforming owner's break.
- Both keep the same CRC, run length and configuration, the new CRC settings
  included.

It closed after three additions to the harness. Under NRZI the sync rule
becomes "a sync bit is a 0", because only a change of level can be waited
for. Both harts hold the same sampled levels all through a bit. A break
never carries a stuff bit. `check_sync.py` now checks the first of these on
the USB program: its 2 sync bits each send a 0.

It is not vacuous. 11 new planted bugs, at least one in each new feature, all
break the proof, and so does removing the NRZI sync rule: 29 in all, plus
the one expected survivor. All 13 covers are reached, 5 of them new.

Limits, stated plainly:

- The jump a listener takes on a break (`on_break`) is outside the subset. It
  makes the two harts' control flow differ on purpose, which a lockstep proof
  cannot follow. `claim`, `choice`, `set` and traps are outside too. So the
  USB program itself is still not proven, only the line code it is built
  from.
- A program may turn the pair on but not off again, and the pair is fixed to
  pin 1.
- Under NRZI the proof relies on the line not moving between a listener's
  last sample and a sync bit. That holds inside the subset, which has no
  `set`. The USB program releases its lines with `set`, and `check_sync.py`
  does not check this half of the rule.
- The smallest bit time is still 4 ticks.

Checks: lint is clean, cocotb is 5 of 5 and the replay is 631 of 631. The
hart and chip planted-bug sets were not rerun, because outside the debug
outputs the Verilog did not change.

### One protocol proven whole: UART

The proof above covers part of the instruction set for any program, and no
complete protocol fits inside it. `rtl/uart_ind.sv` is a second unbounded
proof that goes the other way: it fixes the program and proves all of it, on
the real Verilog. The program is the one `protocols.uart()` returns.
`rtl/gen_uart_rom.py` takes its words from the assembler and stops if the
program has changed shape, so the proof cannot pass on an old copy.

It needs its own proof because `claim` puts the receiver two ticks behind the
sender on purpose. A receiver leaves `claim` only when it sees the line fall,
two ticks after the sender drove it, and stays two ticks behind to the end of
the frame. So the two harts cannot be compared tick for tick. This proof
compares the receiver with the sender as it was two ticks earlier.

**A bug found on the way.** Writing down what the proof may assume about an
undriven line exposed a start-up fault in the UART program. A hart sees a pin
two ticks after it is driven, and the first `claim` ran one tick after the
`set`. On a push-pull pin that read low before the program started, the
sender took the old level for a line in use, left the `claim` with an empty
queue and sent `0xFF`, which the receiver stored. It was reproduced in the
model and on the chip's Verilog with a pull-down on the pads: hart 1 returned
`FF A5 3C` for the two bytes sent. Loopback hid it, because an undriven line
reads high there, and the older pad scenarios hid it because they queue data
before they start the harts.

One more tick between `set` and `claim` stopped the stray byte but made the
receiver garble the first frame (`0xE9` for `0xA5`). It had only ever sampled
the line low, and a `sync` wait needs one sample of the other level before it
counts a change. The fix kept is one bit time of idle before the first frame,
`p.step("TX", A, 1, bit, free=True)`, which gives every hart a sample of the
high line. The program is now 9 instructions. It is loaded at run time, so
the chip did not change. Costs: the first frame starts one bit time later,
and for its first half bit time a receiver is not yet waiting for a start
bit.

Free in the proof, so the result holds for every choice: the bit time, from
8 to 2047 ticks; the bytes and when they arrive; the address the program is
loaded at; what the line reads while undriven, on every tick; the three
unused pins; and the contents of the 55 words outside the program.

What it claims:

- DATA. Every byte the receiver stores is the byte the sender last took from
  its queue. Takes and stores alternate, so no byte is lost, repeated or
  invented, and the sender never sends from an empty queue.
- WIRE. A monitor that sees only the wire, from the tick the sender first
  drives it, reads standard frames: a start bit low, the eight bits of the
  byte least significant first, and a stop bit high, each for exactly one bit
  time. Every start bit follows at least one bit time of high line. So the
  sender is correct for any receiver that samples inside the bit, not only
  for a Janus one.
- CLEAN. Neither hart counts a violation, loses arbitration, clears its queue
  or stores anything else, and the receiver never drives.
- LIVE. A hart rests only in boot, between instructions, in the `claim`, or
  in a bit's edge or mid state, and the last two end within one bit time. The
  receiver leaves the `claim` exactly two ticks after the start bit begins.
  The program counter stays inside the program.

It assumes that both harts leave reset on the same tick with no traps,
prescaler or adversary fault set, and that a queue entry stays until the hart
takes it.

It is not vacuous:

- 34 planted bugs each break it: 7 in the program (one takes the idle bit
  out again), 23 in the hart, 2 in the monitor's own idea of a frame, and 2
  that weaken its assumptions (a queue entry may vanish; bit times down to 4
  ticks). Two more survive, as expected. One is `sync` checking only the
  level, as in the other proof. The other loads the program past the end of
  memory: addresses wrap, so it still works, and the assembler refuses such
  a placement anyway.
- `rtl/sim_uart.sh` simulates the same harness, with every assertion and the
  monitor, on random inputs: 24 runs at bit times from 8 to 2047, 1,748
  frames over 5.3 million ticks, 14 runs starting with the line low, and a
  separate scoreboard for the bytes. No failure. The same simulation fails
  with the idle bit taken out and on a planted hart bug.

Limits, stated plainly:

- A sender and a receiver. A witness runs the receiver's path but is not in
  the proof.
- Both harts start together. A receiver that starts later or in the middle of
  a frame is not covered.
- One clock. The proof says nothing about a far end with its own clock; the
  model tests cover a sender 3% fast or slow.
- Bit times from 8 ticks. Shorter ones are not claimed.
- The queues, pin rotation and host port are outside it; the chip scenarios
  test those.
- Reachability comes from the simulation. A bounded search to the depth of
  one frame was too slow, at about 13 seconds a step.

Checks on this version:

- Model: 84 tests (37, 8, 16, 17 and 6) and 35 of 35 planted bugs. The new
  tests start a sender and a receiver on a line that reads low or high, with
  the queue filled early or late.
- The Verilog replays 643 recorded harts tick for tick, and again with the
  prescaler at 3 and 7.
- Chip scenarios are 67 of 67 with 904 byte checks. The new one starts on
  pads with a pull-down and an empty queue; it fails on the old program.
  cocotb is 5 of 5.
- Planted bugs: 41 of 41 in the hart, 23 of 23 in the chip, and 29 in the
  subset proof plus its expected survivor.
- The subset proof passes at `dwell` 4 and fails at 3 as before, with all
  13 covers reached.
- Synthesis is the same to the cell (317,478 um2, 24,057 cells): only a
  debug output for the proof was added to the hart.

### The witness joins the UART proof

The UART proof had a sender and a receiver. It now runs three harts, one in
each role, so the limit "a witness is not in the proof" is gone. The witness
is the receiver in everything but its role and where its bytes go, and the
proof says exactly that: at every tick it holds the receiver's program
counter, state, bit count, received bits, bit edge and sampled levels, it
never drives, stores, takes or flags anything, and it logs each byte on the
tick the receiver stores it. So the byte the witness logs is the byte the
sender took.

The proof still closes with no new invariant about timing, but the third
hart makes it slower: about 14 minutes, was 2.

It is not vacuous: 37 planted bugs each break it, three of them new and
aimed at the witness (it logs nothing, it stores like a receiver, it samples
another pin), plus the two expected survivors. The harness simulation now has
the third hart and checks the witness's byte against the scoreboard too:
24 runs, 1,745 frames over 5.4 million ticks, 16 runs
starting with the line low, no failure.

Limits that remain: all three harts start together and share one clock, and
bit times start at 8 ticks.

### A second protocol proven whole: SPI

`rtl/spi_ind.sv` proves the SPI program the way `uart_ind.sv` proves UART:
the real program, taken from the assembler by `rtl/gen_spi_rom.py`, on two
real harts. It covers what the UART program never uses: clocked bits, two
data lines moving at once, a byte stream with no gap between bytes, and a
trap.

The target has no clock of its own. It follows each clock edge two ticks
after the controller drives it, so the two are compared by where each stands
in the clock cycle. When CS rises, the trap sends both to `idle` on the same
tick and they are side by side again.

Free: the half period, from 8 to 2047 ticks; the four modes; the load
address; both queues; what the clock and data lines read while undriven, on
every tick; and the unwritten program words.

What it claims:

- DATA. Each side stores the byte the other sent in that slot. The controller
  never sends from an empty queue; the target sends FF when it has nothing.
- WIRE. A monitor that sees only the four wires, and knows only the textbook
  rules for the mode, reads those same bytes: most significant bit first,
  eight bits a byte, each read on the edge the mode names, with both data
  lines still across that edge. The clock moves only while CS is low, and a
  transfer is whole bytes. Without this the proof would only say that the two
  harts agree with each other.
- CLEAN. No violations. The controller alone drives CS, the clock and MOSI;
  the target alone drives MISO, and only during a transfer.
- LIVE. Each hart rests only in a short list of states, and both are back at
  `idle` together when CS has risen.

Almost all of the invariants were found by simulating the harness first and
reading the two harts' timeline off the trace. The proof then needed one
more, and closes in under two minutes.

It is not vacuous. 41 planted bugs each break it: 12 in the program, 21 in
the hart, 2 that both harts share (swapped clock phases, and least
significant bit first), 2 in the monitor's own rules and 4 that weaken its
assumptions. The two shared bugs matter most: the harts still agree with
each other under them. `rtl/sim_spi.sh` simulates the same harness on random
inputs: 52 runs in all four modes at half periods from 8 to 2047, 2,972 bytes each way in 212 transfers over 9.5 million ticks, with a separate scoreboard, and no failure.

Two findings:

- **The target drops a queued byte when a transfer ends.** It takes its next
  byte as each byte ends, before it knows whether the controller goes on. If
  the controller stops there, that byte has left the queue and is never
  sent. It happened in 106 of 212 simulated transfers. A fix needs
  the hart to take the byte only when its first bit goes out, so it is
  recorded as a limit, not fixed.
- **A bouncing CS at start-up can cut the set-up short.** The trap watches CS
  from the first tick. If an undriven CS rose before the controller drove
  it, both harts would jump to `idle` with the mode not yet written. The
  proof assumes an undriven CS holds one level, a pull-up or pull-down, and
  fails within 12 ticks when that assumption is removed.

One assumption turned out not to be needed and was removed: the target's
queue may even lose entries.

Limits: both harts start together and share one clock; half periods start at
8 ticks; no witness (added later, in "The witness joins the SPI and 1-Wire
proofs"); the queues, pin rotation and host port are outside it.

### 1-Wire: a second transaction cleared the target's queue

Found while building a proof harness for the 1-Wire program, before any
invariant was written: the harness simulation showed the target losing
arbitration, which 1-Wire does not have.

When a read ends, the target moves on and waits to send the first bit of a
next byte. If the controller starts a new reset instead, the target takes the
falling edge for a read slot and drives its bit. A 1 on a line held low is
what losing arbitration looks like, and the hart acted on it: it raised the
lost flag and cleared the target's transmit queue. In the model, a target
with bytes queued for the second transaction answered `FF`.

Fix: the program now starts with `mode(lose_to=None)`. It is 30 instructions,
was 29. The chip did not change. One loss remains and is a limit, as in SPI:
the byte the target took ahead when the read ended is never sent.

Checks: a new model test runs two transactions and a planted bug that leaves
arbitration on is caught (9 tests, 5 of 5 planted bugs). The replay cannot
fill a queue twice, so that case runs on the Verilog as a chip scenario
instead, which checks the bytes and that no flag is raised. Replay 643 of 643
at prescalers 0, 3 and 7; chip scenarios 68 of 68 with 917 byte checks.

The proof came next.

### A third protocol proven whole: 1-Wire

`rtl/onewire_ind.sv` proves the 1-Wire program the way `uart_ind.sv` and
`spi_ind.sv` prove theirs: the real program, taken from the assembler by
`rtl/gen_onewire_rom.py`, on two real harts. It covers what the other two
never use: an open-drain line both sides pull low, traps on how long the line
is held, a loop counter, and a stretch where the harts are out of step.

The timings are fixed numbers of ticks, so the invariants give every counter
its exact value at every point of the program. The two harts run side by
side everywhere except in `idle` and the first 130 ticks of a reset pulse.
There the target has gone on to a next read: it takes a byte, takes the
reset pulse for a read slot, sends one bit into it and waits for a second
slot. The width trap fires in both on the same tick and they are together
again. In the tightest case the target reaches its wait on the very tick the
line falls, with nothing to spare.

Free: the load address, both queues, the three unused pins on every tick,
and the unwritten program words.

What it claims:

- DATA. The target stores the byte written. The controller stores every byte
  read, and a presence byte whose top bit is 0. It starts a transaction only
  with a byte to write and reads one byte per token. Nothing else is stored
  or taken.
- WIRE. A monitor that sees only the wire and knows only the textbook rules
  reads those same bytes, least significant bit first, from the level in the
  fifteenth tick of each slot. Every low is a slot of at most 120 ticks or a
  reset of at least 480. The presence pulse starts 15 to 60 ticks after the
  reset and lasts 60 to 240. Falls are at least 61 ticks apart.
- CLEAN. No violations, no arbitration loss, no other pin touched.
- LIVE. Each hart rests only in a short list of states.

The invariants were written from the harness simulation's trace and all held
in simulation and in the solver at the first attempt. The proof closes in 40
seconds.

It is not vacuous. 46 planted bugs each break it: 18 in the program, 16 in
the hart, 1 that both harts share (most significant bit first), 7 in the
monitor's own rules and 4 that weaken its assumptions. `rtl/sim_onewire.sh`
simulates the same harness on random inputs: 20 runs, 57 transactions, 57
bytes written and 743 read over 595,590 ticks, with a separate scoreboard,
and no failure.

What the exact numbers show:

- **The reset pulse is 482 ticks on the wire, 2 over the 480 minimum.** Each
  trap cuts the step before it short: 131 ticks to the first trap, 170 to
  the second, 181 to the release. The monitor rule fails at 483.
- **The presence pulse starts exactly 15 ticks after the reset ends,** the
  minimum, and lasts 120. The monitor rule fails at 16.
- **Falls are 70 ticks apart when writing and 64 when reading.** The monitor
  rule fails at 65.
- **The step after the first trap would let go of the line one tick after
  the second trap fires.** With the reset trap one tick later the proof
  fails.

These margins are in ticks. With a crystal clock they hold; a clock more
than 0.4 % fast would make the reset shorter than 480 microseconds. Longer
steps would widen them. The program is unchanged for now.

Limits: both harts start together and share one clock; one target; no
witness (added later, in "The witness joins the SPI and 1-Wire proofs"); no
prescaler in the proof, so one tick is one clock (see "The prescaler only slows a hart down"); the queues, pin rotation and
host port are outside it. As in SPI, the byte the target took ahead when a
read ended is never sent.

### 1-Wire timing margins widened

The proof's exact numbers showed a program that met the standard with almost
nothing to spare, so a tick only slightly short would break it. The program
now has room on both sides, and the proof reads every timing from the
program's own words: `rtl/gen_onewire_rom.py` emits each step's length, and
each count in the invariants is written in terms of those lengths. The next
timing change needs no edit to the proof, and the generator checks the few
conditions the formulas take for granted.

| On the wire | Standard | Was | Now |
|---|---|---|---|
| Reset pulse | 480 or more | 482 | 522 |
| Reset end to presence pulse | 15 to 60 | 15 | 30 |
| Presence pulse | 60 to 240 | 120 | 80 |
| Controller reads presence, after the reset end | 60 to 75 | 73 | 68 |
| Reset end to first slot | 480 or more | 435 | 520 |
| Read slots, fall to fall | 61 or more | 64 | 70 |
| Reset trap before the suspect step lets go | | 0 | 31 |

The reset end to first slot was 435, short of the standard's 480. The
monitor did not check it. It now does, and on the old program that rule
fails at once in simulation. A real device has long finished its presence
pulse by 435, so nothing failed, but it was out of the standard.

The reset and the recovery after it now hold with a tick up to 7 % short.
The controller's presence read sits inside the window every device's pulse
must cover, with 8 ticks of room on one side and 7 on the other.

One timing is unchanged on purpose: a written 0 stays 60 ticks low, the
standard's minimum. One program serves both roles. In a write slot the
target follows the same steps as the controller, so a longer 0 also makes
the target later to catch the next slot. With 66 low, two model tests failed:
the target missed slots from a reference controller that runs them 70
apart, the usual timing. Measured in the
model, the target follows a master's slots of 65 ticks or more and misses
them at 64 or less. The standard allows down to 61. Both are limits of
sharing one program between the roles.

Checks: the proof closes in 39 seconds. Widening the suspect step made one
invariant too loose: it allowed states past the moment the reset trap must
fire, and induction failed until it was bounded by the hold count. 50
planted bugs each break the proof, 4 of them new: each changes one timing in
the program, word and step length together, so the proof's own formulas
follow it. A reset of 479 ticks, a first slot 479 ticks after the reset, a
presence pulse 14 ticks after it and read slots 60 apart are each caught by
the textbook rules alone. Four older planted bugs tightened a monitor rule
by one tick past the old timings, and with the wider margins they no longer
bit. They now sit one tick past the new ones: 71 ticks between falls, a
reset of 523, presence 31 ticks after the reset and under 80 long. Each
breaks the proof. The harness simulation: 20 runs, 50 transactions,
50 bytes written and 750 read over 626,058 ticks, no failure. Model tests 9
of 9.

### Fix: a byte the target took ahead was lost

The SPI and 1-Wire proofs both recorded the same limit. A target takes its
next byte before it knows it will send it: in SPI as each byte ends, before
it knows whether the controller goes on; in 1-Wire when a read ends, before
it knows whether another read slot comes. If the controller stops instead,
the byte has already left the queue and is never sent. In the SPI harness
simulation this happened in 106 of 212 transfers.

The fix is a new instruction flag, `keep`, on `load` (bit 24) and on a
clocked stream's refills (bit 12). A byte taken with it is copied but stays
at the head of the queue, and leaves as its last bit goes out. A trap, an
arbitration loss or another load before then drops the copy, and the byte
is sent next time. In the hart it is a 4-bit count of the bits still to go.
A flag and not a new rule for every load, because one load needs the old
behaviour: the 1-Wire controller takes a read token it never sends, and the
token must leave the queue at once.

The SPI program now has the target load with `keep` and the stream refill
with `keep`; the 1-Wire program has the target's read load with `keep`.

The two proofs now claim it (KEPT): a kept byte is popped exactly when its
keep count runs from 1 to 0 on a tick with no trap, the count is always the
bits of the byte still to go, and while a byte is kept it is the head of its
queue. Together: no byte leaves a queue unsent. For this they now assume
what janus_fifo already does, that the head of each queue stays until it is
popped. The SPI proof first allowed the target's queue to lose entries at
random; that freedom had to go, since a byte that vanishes on its own cannot
be kept.

Writing the SPI claim needed one more invariant: the controller's first
byte comes from an ordinary load, so it is never kept. Both proofs close.

The new count also broke the UART proof at first, though UART never uses
`keep`. The solver may start any register at any value, and nothing said the
count was 0, so a phantom kept byte could pop the queue at a random tick.
The proof now states that no hart ever holds a kept byte, and closes again.
The lockstep proof needed nothing: it leaves the pops unconnected.

One SPI planted bug survived the change: a controller that ends every
transfer after one byte. Before, only its odd queue pops gave it away. With
`keep` the unsent bytes stay queued and go out one per transfer, all
correct, and nothing the proof claimed ruled that out. It now claims what
streaming means: a transfer ends only when the controller's queue is empty.
The bug breaks the proof again.

Checks: two new model tests, an SPI case in all four modes and the 1-Wire
two-transaction test, each fail on the old model and pass on the new. The
Verilog replay compares the changed hart with the changed model tick for
tick: 643 of 643 at prescalers 0, 3 and 7. The replay fills each queue once,
so two chip scenarios run the cases that refill it: `spi_two_transfers`, and
`onewire_two_transactions`, now with a third transaction that reads the
next queued byte. 69 of 69 chip scenarios, 938 byte checks. The SPI harness
simulation now finds no byte taken ahead and dropped, in 213 transfers.
Eleven new planted bugs each break their proof: a kept byte popped at once,
popped one bit early, never popped, kept through a trap, a refill that
ignores the flag, and each program without the flag. One older SPI bug now
survives, as it should: it removes the pop from the ordinary refill, which
the SPI program no longer uses.

Cost at synthesis: 8 flip-flops, a 4-bit count in each hart, and 348 cells
in all, 0.55 % of the area (317,478 to 319,235 square micrometres). Lint
gives the same warnings as before, none of them about the new code.

### The witness joins the SPI and 1-Wire proofs

Both proofs now run three harts: controller, target and witness, the last
with a queue of its own that it never uses. In each the witness is where the
target is on every tick: the same word, state, bit count, bit edge, received
bytes and sampled levels. Neither owns the clock or a choice. The target's
own bits take it no other way, because every hart shifts in every data bit
on the line, its own included. So one equality is nearly all the proof
needed, as in I2C; each passed on its first solver run.

What each claims of the witness: it drives nothing, counts nothing and takes
nothing from its queue. In SPI it logs both bytes of every slot, the one on
MOSI and the one on MISO, on the tick the target stores the first; the MISO
byte is the one the target sent. In 1-Wire it logs the presence byte, the
byte written and every byte read, each on the tick the hart it is for stores
it. The benches compare the witness's log with their own scoreboards.

The same change moved three proofs to faster solver settings. SPI and 1-Wire
now run Bitwuzla at depth 12, where Yices took 4 minutes and 1 minute 46
seconds with the witness (both pass); they need depth 12, as their
invariants do not close at 4. UART runs Bitwuzla at depth 4 and passes in a
minute, where Yices at depth 12 took about 14. Official runs: SPI 40
seconds, 1-Wire 38, UART 59. Their planted-bug scripts now run eight bugs at
a time and simulate each first, as the later proofs' scripts do.

Results. SPI: 56 planted bugs, 7 of them new and aimed at the witness; 55
break the proof, 49 in simulation and 6 by the solver, and the one survivor
is the expected one (a refill that leaves its byte queued, which SPI's
`keep` refills never use). The harness simulation: 52 runs in all four
modes, 2,972 bytes each way in 212 transfers, no failure. 1-Wire: 59
planted bugs, 5 new; all 59 break it, 57 in simulation. The harness
simulation: 20 runs, 59 resets, 59 bytes written and 741 read, no failure.
UART, unchanged but for the solver: 39 planted bugs, 37 break it, and the
two expected survivors survive; 24 runs, 1,745 frames, no failure.

In both, the witness bugs fail a claim about the witness, but one: a witness
that claims the bus like a controller is brought back in step by the next
start condition before it does anything, and breaks only the equality.

With this, all six protocols are proven whole in all three roles at once.

### A fourth protocol proven whole: I2C

`rtl/i2c_ind.sv` proves the I2C program the way the other three proofs
prove theirs: the real program, taken from the assembler by
`rtl/gen_i2c_rom.py`, on three real harts: a controller, a target and a
witness. It covers what the others never use: two traps that fire on one line's edge while the other line is high
(START and STOP), an address match after which a target that was not
addressed steps aside as a witness, branches on the bit just read (the R/W
bit, ACK and NACK), a choice on the head of the controller's queue between
data, STOP and RESTART, and clocked bits on open-drain lines, where the
controller lets the clock go and waits to see it rise.

Both harts read SCL on the same tick, so they run side by side almost
everywhere: in a clocked bit the target waits for the clock's edge while the
controller counts down to it. They part in two places. While the controller
sends a START from `idle`, the target is still in the claim, and the START
trap brings it along. And when the controller's queue ends a write, with a
STOP or RESTART entry or with nothing, the target does not own that choice:
it goes on into the next byte and waits there for the clock. SCL rises once
more, for the STOP or the repeated START, and the target reads that as the
byte's first bit. The trap that follows brings both harts back together,
and because the target is only at the first bit, it counts no broken byte.

The witness is where the target is, on every tick: the same word, state, bit
and received byte. A target that is not addressed steps aside as a witness
after the match, and an addressed one differs from it only in what it drives.
Neither owns the clock or a choice, so neither can go another way. That one
equality is nearly all the proof of it needed.

Free: the half period, from 8 to 2047 ticks; the target's own address, so
it may or may not be the one sent; the load address; the witness's own
address; the three queues, with data and STOP or RESTART entries arriving at
any time (the witness never uses its own); the two unused pins on
every tick; and the unwritten program words.

What it claims:

- DATA. The target stores the address and every byte written, each the one
  the controller took from its queue. The controller stores every byte read:
  the one the target took, or FF when it had none. The controller takes an
  entry only to send it, or a STOP or RESTART entry that ends a write, and a
  transaction from `idle` starts only with an entry to send.
- WIRE. A monitor that sees only SCL and SDA and knows only the textbook
  rules reads those same bytes, most significant bit first. The target
  acknowledges the address only when it is its own, and then every byte
  written; the controller's acknowledge is the top bit of its queue entry. A
  START or STOP comes only between bytes and only from the controller. And
  the timing rules in the table below.
- WITNESS. The witness drives nothing, takes nothing from its queue, and logs
  every byte of every transaction on the tick the hart it is for stores it:
  the address, whoever it is for, each byte written and each byte read.
- CLEAN. No violations, no arbitration loss, no other pin touched, and the
  target never pulls SCL.
- LIVE. Each hart rests only in a short list of states, and the target is at
  the controller's word except in the two places above.

A target stores every address byte it sees, its own or not, before the
match: that is how its host learns what the bus did. A model test already
asks for it, and the proof claims it.

The invariants were written from the harness simulation's trace. The solver's
counterexamples then showed six more, each a value it was otherwise free to
choose: the target's bit count, the level a timed bit is about to drive, the
source of the bit the target waits for, the R/W bit that chose the path, and
the monitor's own copy of it. The proof closes in 75 seconds with Bitwuzla at
depth 4, on the witness's first solver run. Yices at depth 12, which it used
before, took 16 minutes without the witness and 44 with it, and passes too.
Depth 4 is as sound as 12; it needs invariants strong enough to close in 4
steps, which these are.

It is not vacuous. 54 planted bugs: 18 in the program, 23 in the hart, 1
that both harts share (least significant bit first), 8 in the monitor's own
rules and 4 that weaken its assumptions. 52 break it. Two survive, as they
should: a claim that ignores a falling line, since the target leaves `idle`
only through the START trap, which runs first; and an owner that does not
wait for a released line to rise, since nothing here holds one low. Each
bug is first simulated in the proof's own harness, and 49 fail one of its
assertions on a real run, which already means the proof cannot pass; the
solver breaks the other 3, which weaken an assumption. Six are aimed at the
witness: it logs nothing, stores as a receiver does, sends the target's bits,
owns the controller's choices, answers its own address, or claims the bus.
All but the last fail a claim; a witness that claims early is brought back by
the START trap before it does anything, and breaks only the equality.

A fifth assumption, that the target's queue keeps its head until popped,
turned out not to be needed and was removed: the target reads the queue
only on the tick it takes the byte. `rtl/sim_i2c.sh` simulates the same harness on random
inputs, with its own scoreboard that decodes the two wires separately: 26
runs, 2,018 bytes in 782 transactions (258 writes and 124 reads
acknowledged), 521 NACKs and 107 repeated STARTs over 8.8 million ticks, no
failure. The scoreboard compares the witness's log with every byte on the
wires, and now and then the controller sends the witness's own address.

#### Fix: the bus was free for only 4 ticks between transactions

Before writing timing invariants, the harness simulation measured each
timing rule on the wire. All of them scaled with the half period but one:
from a STOP to the next START the bus was free for 4 ticks, whatever the
half period. After a STOP the trap sent both harts to `idle`, and a
controller with an entry queued started again at once. I2C asks for the bus
to stay free at least as long as the clock's low time, 4.7 µs in standard
mode, so every device sees it idle; at a 1 µs tick, 4 ticks is 4 µs.

The program now waits a half period at `idle`, with SDA released, before it
claims the bus. It is 43 instructions, was 42; the chip did not change. A
new model test queues two writes back to back and checks the gap; it fails
on the old program. Model tests 42 of 42, replay 645 of 645, chip
scenarios 70 of 70 and cocotb 6 of 6.

| Rule | On the wire, in ticks | Proven |
|---|---|---|
| SCL low | HALF + 2 | at least HALF |
| SCL high | HALF + 1 | at least HALF |
| SDA still before SCL rises (setup) | HALF − 1 | at least HALF − 1 |
| SDA still after SCL falls (hold) | 3 | at least 2 |
| SCL high before a repeated START or a STOP | HALF | at least HALF |
| SCL high after a START | HALF + 3 | at least HALF |
| Bus free, STOP to the next START | was 4, now HALF + 3 | at least HALF |

At a 1 µs tick and HALF = 8, the smallest the proof covers, a 53 kHz clock,
every standard-mode rule now holds: SCL low 10 µs (4.7 asked), high 9
(4.0), setup 7 (0.25), START setup 8 (4.7), START hold 11 (4.0), STOP setup
8 (4.0), bus free 11 (4.7; it was 4), and a data bit is on SDA 3 µs after
SCL falls (3.45 at most).

Limits: the harts start together and share one clock; one controller, one
target and a witness, so no arbitration between controllers; no device holds SCL low,
so no clock stretching (the program waits for a stretched clock and a model
test checks it, but the proof does not cover it); no prescaler (see "The prescaler only slows a hart down"); the queues,
pin rotation and host port are outside it, though the target's queue may
even lose entries. A read always ends with the
controller's NACK and a STOP: the program has no repeated START after a
read.

### A fifth protocol proven whole: CAN

`rtl/can_ind.sv` proves the CAN program the way the other four proofs prove
theirs: the real program, 35 words taken from the assembler by
`rtl/gen_can_rom.py`, on three real harts. Two start as possible senders. Hart
a has a queue of frames to send; hart b's queue stays empty, so it always
ends up the receiver. Hart c is a witness. Or no receiver is there, and hart b
is a second witness. It covers what the others never use: a claim that
decides the role by whether the hart has a frame to send, bit stuffing sent
and checked, a CRC computed as the bits go and checked by the receiver, a
loop whose count comes from a received field, resynchronisation on falling
edges, an ACK slot the receiver drives inside the sender's frame, and a hold
trap that brings both back to `idle` after 20 recessive bit times.

The receiver is the sender two ticks late, from the middle of the start of
frame to the ACK slot: it sees the bus two ticks after the sender drives it,
and so does each step it takes. The two part around the ACK. The receiver
pulls the ACK slot low two ticks into it, as it sees the slot two ticks
late, and the sender, a listener there, moves its bit edge to that fall from
a bit time of 16 ticks on. From the ACK on, the sender runs 4 ticks late and
the receiver 2.

The witness is in step with the receiver up to the ACK slot. There it listens,
moves its edge to the ACK's fall, which it sees 4 ticks into the slot, and
runs 4 ticks late from then on. With no receiver the slot stays recessive and
nobody's edge moves.

Free: the bit time, from 11 to 2047 ticks; the load address; hart a's queue,
with any entries arriving, changing or leaving at any time; the three unused
pins on every tick; what the witness finds in its queue, which it never uses;
whether a receiver is there; and the unwritten program words. Assumed: the
harts leave reset together with the program's hold trap set; when hart a takes a
control field, an entry is there with RTR and IDE clear, as a host that
queues base data frames gives it; and the bus is open drain, low exactly when
a hart pulls it low.

What it claims:

- DATA. Each hart stores each field as hart a sent it: the top three bits of
  the identifier, the other eight, the control field and every data byte,
  and pushes exactly when it stores. The witness logs each field on the tick
  the receiver stores it.
- WIRE. A monitor that sees only the bus and knows only the textbook rules
  for a base data frame reads a dominant start of frame, an identifier,
  dominant RTR and IDE bits, a length and as many data bytes as it asks for
  (8 at most), each byte the one hart a took, then a CRC equal to the
  monitor's own CRC-15 of the bits before it, after five equal bits always a
  stuff bit of the other value, then a recessive CRC delimiter, an ACK slot
  that is dominant when a receiver is there, and 11 recessive bits. Every bit lasts exactly the bit time: the
  bus changes only where a bit starts, except for the receiver's ACK, which
  starts and ends two ticks into its bits.
- VIOLATIONS. Every hart counts each frame nobody acknowledged, once, as it
  reads the ACK slot, and nothing else. With a receiver there are none.
- CLEAN. No arbitration loss, no queue cleared, no other pin touched. The
  witness drives nothing and takes nothing from its queue.
- LIVE. Each hart rests only in the states of timed bits and the claim, and
  between frames both wait at `idle`.

Below 11 ticks a bit is not exact: at 8 to 10 ticks the bit after the
control field runs one or two ticks long, because the six instructions
between the last control bit and the next data bit take longer than the
half bit left. 11 ticks at the chip's 25 MHz is 2.27 Mbit/s, above classic
CAN's 1 Mbit/s.

The invariants were written from the harness simulation's trace, then from
the solver's counterexamples. Most of those were values the solver was free
to choose and a real run never reaches: the monitor in its unused fourth
state, a counter past the instruction's last bit, the bus history just
before a start of frame, the monitor's CRC before the first bit. Two came
from 12-bit and 16-bit sums that wrap: at long bit times a fall a bit time
old and the idle count near 65,535 looked like small numbers. One was a real
bug, below.

The proof runs with Bitwuzla at depth 4 and closes in 32 minutes on a machine
running three other solvers. With the sender and receiver alone it took 9, and
13.5 with the witness and a receiver always there. Yices, which the other
proofs use, did not finish the last query of the first version in 4 hours 40
minutes. Depth 4 is as sound as the 12 of the other proofs; it needs stronger
invariants, which this one has.

It is not vacuous. 45 planted bugs: 13 in the program, 20 in the hart, 1
that both harts share (least significant bit first), 6 in the monitor's own
rules, 1 in which hart sits where and 4 that weaken its assumptions. 43 break
it. Two survive, as they should: a receiver that never finds a bad CRC, since
every frame here is good; and a wrong input lag in `sync`, which the
resynchronisation right after the start of frame corrects. 40 fail one of the
harness's assertions on a real run, which already means the proof cannot pass;
the solver breaks the other 3, which weaken an assumption. One of the hart
bugs undoes the fix below. Six are aimed at the witness (it logs nothing,
stores as a receiver does, acknowledges, counts no violations, claims, codes
every bit as 0) and two at a missing ACK. The bugs in its log, its ACK and its
count, and a listener that ignores a missing ACK, were checked to fail a
claim, not only an invariant.

A fourth assumption, that an entry stays at the head of hart a's queue until
it is popped, turned out not to be needed and was removed: hart a reads its
queue only to claim the bus and on the tick it takes a byte, and a byte taken
from an empty queue is FF, which the claims follow.

`rtl/sim_can.sh` simulates the same harness on random inputs, with its own
scoreboard: 76 runs at bit times from 11 to 2047 ticks, 22 of them with no
receiver; 1,168 frames (154 with fewer data bytes queued than their length
asks for, sent as FF) and 9,703 fields received over 23.3 million ticks, no
failure. The scoreboard compares the witness's log with what the receiver
stores and counts the missing ACKs. 36 of the runs queue each frame one to
eight ticks before the hold trap would fire, at bit times 11, 16, 41 and 49,
where the bug below was.

With no receiver the recessive run before the hold trap is longer, and the
solver found a tick on which the harts differ. At a bit time of 41 ticks, when
the frame's last dominant run was five bits, the last fall turns exactly 1,024
ticks old, where a hart forgets it, on the tick the trap fires. A hart that
traps skips that step for a tick. A sender already pulling the bus low does
not trap and forgets the fall a tick before the others. Nothing uses the fall
on that tick; the proof says so instead of claiming the harts equal.

#### Fix: the hold trap could cut off a start of frame

The proof found it. The hold trap sends both harts back to `idle` after 20
recessive bit times. A hart counts that time from the bus as it sees it, two
ticks late, so its count ran on for two ticks after it pulled the bus low
itself. If the host's frame arrived so that hart a drove its start of frame
on the tick before its count reached 20 bit times, the trap fired on the next
tick: hart a went back to `idle` with the bus still low. Both harts then
claimed the receiver role, read the start of frame and received a frame of
recessive bits, and each pushed a three-bit identifier field, 111, to its
host before a stuff error sent it to `BAD`. Hart a's frame was not lost: it
went out after the next 20 idle bits. Random tests never hit the one tick it
takes. The harness simulation now does: `+race=K` queues each frame K ticks
before the trap, and K = 5 reproduced it at bit times 11, 16 and 49.

A hart now does not count a line as held while it is itself pulling it away
from the hold level; an open-drain pin driven 1 is released, not pulled.
`janus.py` has the same rule. 1-Wire is unaffected: its traps watch for low,
and its open-drain harts never drive high. USB's idle timeout starts again
two ticks sooner when the hart drives DM itself. UART, SPI and I2C use no
hold traps. Cost: 383 um2 per hart, 0.6% (67,251 to 67,634 um2
synthesized). Model tests 42 of 42, 16 of 16 for CAN, 17 of 17 for USB, 9
of 9 for 1-Wire and 6 of 6 for the adversary; replay 645 of 645; chip
scenarios 70 of 70 with 1,028 byte checks; cocotb 6 of 6; the 1-Wire proof
passes again and its harness simulation is clean.

Laid out locally with the same flow and settings as GitHub's, the fixed chip
did not route at the old 45% density: after 33 passes of its first round the
router still had 144 violations, where a good layout clears its first round
in about a dozen, the pattern that ran GitHub's job out of time before. At
42% it routed in rounds of 15, 10, 7 and 3 passes, and at 40% in 11, 11 and
4, so `PL_TARGET_DENSITY_PCT` is now 40. No logic changed. The layout at 40%:

| | f2488cb, 45% | Hold fix, 40% |
|---|---|---|
| Utilisation | 33.2 % | 32.7 % |
| Route DRC, Magic DRC, antenna, LVS | 0, 0, 0, 0 | 0, 0, 0, 0 |
| Setup slack, slow corner, 40 ns clock | 13.34 ns | 11.42 ns |
| Hold slack | 0.121 ns | 0.104 ns |
| Max slew and max cap warnings | 30 and 1 | 40 and 0 |

The gate-level test passes 6 of 6 on its netlist.

On GitHub, at fb666c7, it then passed the full flow: layout in 1 h 55 min,
the precheck, and the gate-level test in 2 min; the next commit, c207a95,
passed it again. Two runs there failed for reasons outside the
design: that commit's first attempt lost its PDK download to a dropped
connection before synthesis began, and the gate-level job of the I2C commit
(fd26068) hung for 6 hours in `apt-get` before any test ran.

The trap can still fire on the tick before hart a would drive, which only
sends hart a back to claim again, and at hart b on the tick after, as b sees
the bus low a tick later; b then claims the receiver role on the next tick as
usual. The proof covers both.

#### Finding: an `else` after an assertion hid it from the harness simulations

In SystemVerilog, an `else` after `assert (x);` belongs to the assertion, as
what to run when it fails. Yosys reads it as the `if`'s `else`, so every
proof checked what it says. Icarus Verilog follows the standard: in the
harness simulations, an assertion written that way never reported a
failure, and the branch after it never ran. Five harnesses had it: CAN 30
times, 1-Wire 24, UART 7, I2C 5 and SPI 2. Each such assertion is now
wrapped in `begin` and `end`, which both tools read the same way; yosys
builds the same checks from the wrapped files. With every assertion live,
the UART, SPI, 1-Wire and I2C harness simulations still pass, so nothing was
hiding there. In the CAN harness the first live run caught the receiver's
trap firing one tick into a start of frame, which the claims then allowed.

The full final check on the design with both changes: planted bugs 29 of 29
in the chip and 41 of 41 in the hart, and in the proofs 29 for the subset,
37 for UART, 48 for SPI, 54 for 1-Wire, 46 for I2C and 34 for CAN, plus
their expected survivors; the UART, SPI, 1-Wire, I2C and CAN proofs pass, the
subset proof passes at `dwell` 4 and fails at 3 as before, and all 13 of its
coverage points are reached; the five harness simulations are clean. The
I2C proof took 30 minutes on a loaded machine, so the final check now gives
it an hour.

#### Two senders, in simulation

The proof keeps hart b's queue empty. `rtl/tb_can_arb.v` gives both harts a
queue. Each round queues a frame for each, the second from 6 ticks before to
6 ticks after the first, and checks that both harts store exactly the frames
that went out, the winner's when they arbitrate (the lower identifier), that
the loser's queue is cleared, and that neither counts a violation. A hart
that claims the bus before it sees the other's start of frame drives its own
up to 4 ticks later, as it sees the bus 2 ticks late and runs 4 instructions
from the claim to its start of frame; from 5 ticks apart the later one sees
the first start of frame in time and sends after it. A sender does not
resynchronise, so in arbitration the two harts' bits stay that far apart.

From a bit time of 12 ticks every skew works: `rtl/sim_can_arb.sh` makes 84
runs at bit times from 12 to 217 ticks, 1,296 rounds, 931 of them arbitrated
and 290 sent one after the other, with no failure. At 11 ticks a bit is read
5 ticks into it, which a hart sees 2 ticks late: 3 ticks into the bit on the
bus. A sender 4 ticks later is then still holding its start of frame
dominant, so the earlier sender reads the first identifier bit as dominant,
drops out of an arbitration it was still in, and as a receiver that read
that bit wrong it counts violations; at a skew of 4 the other way the other
hart does the same. The sample point less the two ticks of lag must come no
earlier than the later sender's edge, so half a bit must be at least 4 + 2
ticks: two senders need a bit time of at least 12 ticks, 2.08 Mbit/s at
25 MHz.

#### The arbitration proof

`rtl/can_arb_ind.sv` runs the program on three harts, two possible senders
with both queues free and a witness, at bit times from 12 to 2047 ticks. It
claims that the monitor reads the
winner's frame (the smaller identifier), a sender stores each field as it
took it and both harts store the same fields, only the loser loses and its
queue is cleared as it does, and that the bus changes only where the
winner's bits start, or while two still send, where either sender's do; the
ACK falls in its slot at most 6 ticks in and lasts a bit. The witness drives
nothing, counts nothing, and logs each field of the winner's frame once, as
the monitor read it from the bus. It assumes that two
frames that arbitrate have different identifiers. It passes: k-induction at
depth 4 with Bitwuzla, 48 minutes on a machine running three other solvers
(`rtl/prove_can_arb.sh`), 26 before the witness joined.

The invariants describe each hart by its role and its offset: how many ticks
its bits start after the monitor's. The first start of frame sets 0, a second
sender's its skew (up to 4), a receiver 2. A loser keeps its own until it
moves to 2 ticks after the winner's, which an earlier loser does only when
that is within a quarter bit. In the ACK slot the sender listens too, and
moves to the receiver's ACK when that is close enough, so after a frame the
two harts are 2 ticks apart, or up to 4 when the sender could not move. A
hart at offset o holds what a sender on the monitor's grid held o ticks ago,
so each is checked against the monitor's state o ticks back. That state is
rebuilt from the monitor now and its state in the bit before, which one
register keeps: a bit is at least 12 ticks, so 6 ticks back from a bit's
start is past the middle of the bit before. A six-deep history of the monitor
would do the same in simulation, but past the induction's depth of 4 the
solver could fill it with anything. The monitor also logs each field as it
reads its last bit, before any hart stores it, and each hart's stores are
checked against that log. `rtl/sim_can_arb_ind.sh` checks every claim and
invariant once a tick: 75 runs, every skew from 6 ticks either way and runs
where both queues refill as soon as they empty, with no failure. Its
scoreboard compares the witness's log with the fields hart a stores.

The witness is a listener to two senders at once. It joins at 2. While both
send, the bus falls at the earlier one's edges, so it stays there. If the
later one wins, it moves to 2 ticks after that one when that is within a
quarter bit, and in the ACK slot to 2 ticks after the ACK's fall. One case
does not move it: below a bit time of 16 ticks, a receiver whose own start of
frame came 4 ticks after the winner's acknowledges too far from its edge. It
then reads the slot from where it is, still inside the ACK. The offsets were
worked out on paper first, and the simulation agreed with them on its first
run.

`rtl/mutate_can_arb.sh` plants 23 bugs, and each one breaks the proof. 20
fail in simulation: arbitration never switched on or left on, the loser
turned into a witness, kept sending or kept its queue, a sender that loses
on the wrong reading, no stuffing, no resynchronisation, a claim that ignores
a falling line, a recessive ACK, a monitor that crowns the larger identifier
or puts the winner on the earlier sender's grid, another device on the bus,
and a witness that logs nothing, stores as a receiver does, acknowledges,
claims, codes every bit as 0 or does not resynchronise. The solver takes the other three. Bit times of 11 ticks break the claim
that no hart counts a violation, as traced above. Frames that may share an
identifier, and a hart that claims as a sender after seeing a start of frame,
break the invariants that state those limits: the induction can no longer
close, though it gives no run from reset.

Finding: the identifier assumption had a hole. It said that a hart taking its
second identifier byte while the other already had its own takes a different
one. Two harts whose starts of frame come on the same tick take that byte on
the same tick, and then neither has the other's yet. The induction found the
two equal; the assumption now covers taking both at once.

Finding: no claim said that the loser's queue is cleared, only that no other
queue is. The proof's queues are free inputs, so a loser that kept its frame
changed nothing the claims looked at. The claim is now there, and a hart
planted to keep its queue breaks it.

Limits: two nodes at most and a witness; every frame is good, so the checks of
a bad CRC and a stuff error are not covered, though model tests check them; a
missing ACK is covered with one sender, not in arbitration; no error frames or
retransmission, as in the program; base data frames only; the harts start
together, share one clock and see the bus with no propagation delay; no
prescaler (see "The prescaler only slows a hart down"); the queues, pin rotation and host port are outside it.

### The sixth protocol proven whole: USB

`rtl/usb_ind.sv` proves the low-speed USB program the way the other five
proofs prove theirs: the real program, 48 words taken from the assembler by
`rtl/gen_usb_rom.py`, on three real harts. Hart a is the host, with a queue;
hart b is the device, whose one byte to send, the ACK, is in the program, or
a second witness when no device is there; hart c is a witness. It covers what
no other proof reaches: the complementary pin pair, NRZI coding, stuffing of
ones only, a CRC that restarts at all ones and is sent changed by
`xor`, the CRC16 the host hart computes and sends on RESTART, break bits and
a listener's jump on a break, a packet's type read from its PID into the
counter, the turnaround in which the device takes the bus, and a hold trap
that ends the host's wait for a handshake.

#### Three findings, and the program they changed

Writing the proof for the program as it stood turned up three things, all
checked against the USB 2.0 specification itself (section 7.1.18.1 on page
168, and 7.1.19.1), which also settles the three assumptions the hold-out
test above left unchecked:

- The hold trap race. The device took the second host packet of a
  transaction as its data packet, counting packets, and the hold trap ended
  a transaction after 17 idle bit times. Suppose the data packet started
  exactly 17 bit times after the token's end of packet. On that one tick the
  device's hold trap fired and the host's did not: the host was already
  pulling DM low for its SYNC, and a hart's own pull does not count as the
  line held, the fix the CAN proof needed. The device took the data packet as
  a token; the host waited for a handshake that never came and counted a
  timeout. A shared timeout that one side sees two ticks late always has such
  a tick, so no change to the timeout could remove it.
- After the device's ACK, a host with its next transaction already queued
  started it after the larger of half a bit and 10 ticks, and a bit and 2
  ticks: just over one bit time. The specification asks the host for at
  least two bit times of J between packets.
- The host gave up on a handshake after 17 bit times; the specification says
  the host waits at least 18 (a device gives up between 16 and 18).

The other assumptions hold: the device answers 2 bit times and 2 ticks after
the end of packet, within the 2 to 6.5 bit times allowed (7.5 with a captive
cable), and the low-speed rate tolerance is 1.5%.

The program now decides what a packet is by its PID, as a USB device does,
and still fits in the 48 instructions rule 4 allows:

- A data PID (DATA0, DATA1, DATA2, MDATA) has its two lowest bits set, and
  they are the first two sent. The PID goes out as two bits, then six. In
  between, a branch on the last bit and a `counter` that takes the first bit
  from the received byte leave the counter at 1 for a data PID and 0 for any
  other. At the end of packet the device answers a data packet whose CRC16
  checks, however long after the token it came: no timeout decides what a
  packet is, and the race is gone.
- After the ACK the host holds J for a second bit, as it already did
  after its own packets. The device, listening, lets go of both pins as that
  bit starts, and the host's next packet comes at least two bit times after
  the end of packet.
- The hold trap is 18 bit times. It matters only while a handshake is due;
  with none due, every hart claims again on the next tick, quickly enough
  that a device whose trap fires as a packet starts still joins it.
- Every way back to the claim has the counter at 0: a `loop` branch at `end`
  takes it from 1 to 0 after a data packet, so the old `done` block and its
  second counter load are gone.

The first version of this (772f9b6) had no room left to let go of the pins.
Its host drove J from its first packet on, for good, where the old program
left the idle bus undriven: a device could not have signalled on the bus
without a fight, and the host could not have seen it unplugged. The program
now lets go again, at `end`, with two `set` instructions, after every packet
but a good data packet, where the host lets go for the handshake. The two
words came from:

- one `store` for the PID and for the bytes after it, where there were two;
- no `mode` to switch the coder off at the end of packet. The coder now runs
  on through the two bits of J, a 0 and a 1. They take the residual 0x800D of
  a good CRC16 to 0x003E, and that map is one-to-one (checked over all 65,536
  values), so the program compares with 0x003E and, when the J arrives as
  sent, accepts and refuses the same packets. The ACK is now checked for
  stuffing too.

That changes what a fault in those bits does. Of the 140 single-bit faults in
the host's side of a transaction, six end differently than at 772f9b6, all
flagged before and now. In the J after the data packet (two positions) the
device answered; now it refuses, and the host counts up to 8 violations
before it is back at its claim. At the end of the token (three: the second SE0
bit and the two J bits) the transaction went through; now it is lost. In the
J after the ACK the ACK was received before and now, with fewer violations.
The next transaction is clean after every one of them.

Merging the seven 0s of the ACK's SYNC into one instruction would also have
freed a word, but then the host waits for an edge on every one of them, and
`check_sync.py` rejects a sync instruction of more than one bit.

The host still drives J for about a bit and a half after a packet, and two bit
times after a good data packet, where the specification asks for one.

`python test_usb.py` passes all 20 cases with the new program, three of them
new: the next token comes 2.12 bit times after the ACK, a data packet is
answered at every gap tried, across the 17 and 18 bit times where the old
program's timeout fell, and no hart drives a wire once the bus has been J for
8 bit times (772f9b6 fails that one). The timeout case was registered as 16 to
18 bit times, before the specification was read; it now requires 18 to 19, and
the host flags the missing handshake after 18.19. The 14 planted bugs of
`python test_usb.py mutants` are all caught. `python test_adversary.py`
passes: the host owns one more bit, so its sweep is 140 positions, and a
fault in the J after the ACK is flagged as the start of a stray packet. Two
of its checks changed for that: the answered data may now be followed by the
stray byte, so it is looked for anywhere in what the device stored, not at
the end, and the last bit that must be noticed is counted from one bit
further back, which is the same bit as before. The
hart replay passes 771 recordings, the chip scenarios 70 with 1,028 byte
checks, and cocotb 6 of 6.

#### The proof

Free: the bit time, from 11 to 2047 ticks; the load address; the host's
queue, with any entries arriving, changing or leaving at any time, data,
STOP or RESTART; the two unused pins on every tick; and the unwritten program
words. Assumed: the harts leave reset together with the program's hold trap
set; and DP and DM are push-pull with the USB pull resistors, so the undriven
line is J. Nothing is assumed about what the host queues or when, or about
what the device and the witness find in their queues, which they never use.
Whether a device is there is free too.

What it claims:

- WIRE. A monitor that sees only DP and DM and knows only the textbook rules
  for a low-speed packet reads the line as J, K or SE0, never SE1, and J
  between packets. Each packet is SYNC (KJKJKJKK), a PID and further bytes,
  least significant bit first, with a 0 stuffed after every six 1s, then SE0
  for exactly two bit times after a whole byte. Every bit lasts exactly the
  bit time: the line changes only where a bit starts. Each byte the host
  sends is the one it took, FF from an empty queue. After RESTART the host's
  packet ends with two more bytes and its CRC16 checks; the device's packet
  is ACK alone.
- TIMING. Every packet starts at least two bit times after the last one
  ended. Only the sender drives the line in a packet, two drivers never
  meet, and nobody drives either wire from two bit times after an end of
  packet to the next packet, nor before the first.
- HANDSHAKE. The device answers each data packet whose CRC16 checks, 2 bit
  times and 2 ticks after its end of packet, and at no other time. The host
  starts no packet while a handshake is due; with no device there it waits out
  18 bit times of J.
- DATA. The device stores each byte of the host's packets as the monitor
  read it, once, before the next byte or the end of packet; the host stores
  the ACK. The witness logs every byte of every packet, on the tick its
  receiver stores it, and nothing else.
- VIOLATIONS. Each hart counts exactly the data packets whose CRC16 fails,
  within two bit times of their end, and the handshakes that do not come, 18
  bit times and 4 ticks after the packet's end, and nothing else.
- CLEAN. No hart changes its role or touches another pin, the host and the
  device never take as a witness, the witness never drives a pin, and the
  device and the witness never take from their queues.

The invariants follow the CAN arbitration proof: each hart is checked
against the monitor, the packet's sender against the monitor now and the
listener against the monitor two ticks back, rebuilt from the monitor now and
one register holding the bit before, with a step relation between the two.
Between packets each hart runs a fixed sequence after it reads the last J,
then claims. A device whose hold trap fires on a packet's second tick runs
`tmo` and claims, joins a tick later than usual, and is two ticks behind by
its first bit's middle. The coder after the end of packet is a fixed function
of where the bus is: the two bits of J, and after a good data packet the
device's SYNC and ACK, are the same every time. One fact the solver could not
find alone: each CRC bit the chip sends feeds back `xor`'s bit for that
position, whatever the register held, so after k bits the register's low k
bits follow a fixed pattern, and after 16 it holds 0x800D, the residual.

The witness and the missing device were added to a proof that had the host
and the device alone. The witness is checked the same way, as a listener to
every packet: two ticks behind the host as the device is, and two behind the
device as the host is. With no device, the host and both witnesses wait out
the hold trap together, and `tmo` and `lost` bring them back to the claim with
one violation each. Before this the proof never reached `lost`, and no claim
needed the hold trap.

It passes: k-induction at depth 4 with Bitwuzla, 17 minutes
(`rtl/prove_usb.sh`). `rtl/sim_usb.sh` checks every claim and invariant once
a tick: 57 runs at bit times from 11 to 2047 ticks, 15 of them with no device,
8 with the queue driven at random every tick and 8 that hold each packet back
to start on the tick the device's hold trap fires, where 58 packets started in
all; 1,087 data packets (587 with a bad CRC16, 265 queued up to 60 bit times
after the token), 376 answered and 104 never answered, 12,089 bytes stored,
23.3 million ticks, no failure. A scoreboard outside the harness compares the
witness's log with what the receivers store.

`rtl/mutate_usb.sh` plants 51 bugs: 28 in the program, 16 in the hart, 5 in
the monitor's own rules, 1 in which hart sits where and 1 that weakens an
assumption. 50 break the proof. 49 fail one of the harness's assertions on a
real run, among them a data PID read from only one of its two bits or with the
branch inverted, every packet taken as data, no second J after the ACK, the
count left at 1 after it, a counter that ignores its mask, either wire or both
after a token not let go, no hold trap or one of 17 bit times, a missing
handshake not counted, and a witness that logs nothing, stores as a receiver
does, sends the device's bits, counts no violations or codes every bit as 0.
The release bugs, and with no device the hold trap, missing handshake, logging
and violation ones, were checked to fail a claim, not only an invariant.
The solver breaks bit times of 10 ticks, where the instructions between bytes
no longer fit in half a bit. One survives, as it should: a listener that does
not check that a break bit is SE0, since with a correct sender it always is.

The invariants took about 40 counterexamples to write, nearly all values the
solver was free to choose and a run never reaches. One was a bug in the
harness itself: a count of ticks since a bit was read, taken before the read,
wrapped to a large number and switched a hart's drive check off.

Limits: one host, one device at most, and one or two witnesses; every sender
is a Janus hart running the program, so what a witness flags on a faulty bus,
beyond a bad CRC16 from the host's queue and a missing handshake, is checked
by `python test_usb.py` and `python test_adversary.py`, not here; the device
answers any good data packet, without filtering by address or endpoint, as
before; the harts start together, share one clock and see the line with no propagation delay; no prescaler
(see "The prescaler only slows a hart down");
the queues, pin rotation and host port are outside it.

### The full check, with every proof in all three roles

`rtl/final_check.sh` ran end to end on the design at 4989d7c, after the
witness joined the last proofs and three proofs moved to Bitwuzla. The CAN,
CAN arbitration and USB planted-bug sets now run one after another, not
beside the rest, as together they would not fit in the machine's memory.

| | Result |
|---|---|
| Chip planted bugs | 29 of 29 caught |
| Hart planted bugs | 41 of 41 caught, over 5,028,672 replayed ticks |
| Subset proof | passes at `dwell` 4, fails at 3; 29 of 30 bugs, 1 expected survivor; all 13 coverage points |
| UART proof | passes; 37 of 39 bugs, 2 expected survivors; simulation 24 runs clean |
| SPI proof | passes; 55 of 56 bugs, 1 expected survivor; simulation 52 runs clean |
| 1-Wire proof | passes; 59 of 59 bugs; simulation 20 runs clean |
| I2C proof | passes; 52 of 54 bugs, 2 expected survivors; simulation 26 runs clean |
| CAN proof | passes; 43 of 45 bugs, 2 expected survivors; simulation 76 runs clean |
| CAN arbitration proof | passes; 23 of 23 bugs; simulation 75 runs clean, two senders 84 runs clean |
| USB proof | passes; 50 of 51 bugs, 1 expected survivor; simulation 57 runs clean |

Also on the same design: the model tests (42, 9, 16, 20 and 6), the sync
checker, the hart replay (771 recordings), the chip scenarios (70, with
1,028 byte checks) and cocotb (6 of 6) all pass.

## Chip changes after the first green build

### Host readback for bring-up

Two things could not be checked on real silicon through the host port. The
program memory is latches written by a pulse, and nothing could read a word
back. And a hart that sent or received nothing gave no sign of where it was
waiting.

Frame `7h` answers both. It returns a hart's program counter, then its role
and state, then the instruction word it is at. The counter goes out first
and the rest is captured on that same tick, so the six bytes describe one
moment of a running hart. A stopped hart stands at its start address, so
writing the start address and reading `7h` reads the memory back one word at
a time, with no new read path into the memory: the hart's own fetch does it.
The driver has `where()` and `read_program()` for the two uses.

Cost: the hart gains two outputs and no logic. The top gains a 38-bit
capture register. On top of the `keep` fix: 1.7% area (319,235 to 324,568
um2 synthesized, 24,700 cells); the estimated critical path is unchanged, at
7.05 ns. Lint loses one warning, the hart's unconnected `pc` output, and
gains none.

Checks: a chip scenario reads a nine-word program back from address 20
through a stopped hart, then finds two running harts waiting in the `claim`,
each in its own role, before and after a byte goes through. A cocotb test
does the same through the driver. On the design with `keep`: chip scenarios
are 70 of 70 with 1,028 byte checks, cocotb is 6 of 6 and the replay is 643
of 643. Planted bugs: 29 of 29 in the chip, six of them in the new logic; 41
of 41 in the hart; 29 in the subset proof, 37 in the UART proof, 48 in the
SPI proof and 54 in the 1-Wire proof, plus their expected survivors. All
four proofs pass and the three harness simulations are clean.

Layout, run locally with the same LibreLane version, PDK and settings as the
Tiny Tapeout action, on the design with `keep` and the readback, next to the
last design without either that passed on GitHub:

| | Without (e1b7a20) | With keep and readback |
|---|---|---|
| Utilisation | 32.2 % | 33.2 % |
| Route DRC, Magic DRC, antenna | 0, 0, 0 | 0, 0, 0 |
| Setup slack, slow corner, 40 ns clock | 11.97 ns | 13.34 ns |
| Hold slack | 0.118 ns | 0.121 ns |
| Max slew and max cap warnings | 24 and 1 | 30 and 1 |

Placement differs with every change, which is why the slack moved the other
way; both are far from failing.

Limits: the memory can be read only through a stopped hart. A word that was
never written reads as whatever its latches hold.

### Layout time on GitHub

The `keep` commit passed every check but its layout did not finish: GitHub
stopped the job at its 6-hour limit. An earlier commit, 440ab7c, had been
stopped the same way. The job logs show where the time goes. Detailed
routing routes the whole design, adds antenna diodes where a wire needs one,
and routes again, up to three more times. Each round repeats passes until no
violation is left. Most layouts get there in a few passes; some keep a
violation or two the router cannot clear and spend hours on it:

| Layout | Passes in each round | Detailed routing on GitHub |
|---|---|---|
| e1b7a20, before `keep` | 9, 8, 6, 4 | 36 min |
| chip-v2, readback before `keep` | 39, 44, 13 | 224 min |
| b380833, `keep` | 60 and more, 1 violation left for 5 hours | stopped at 6 hours |
| f2488cb, `keep` and readback | 14, 9, 7, 4 | whole layout job 119 min |

The routing is deterministic. A local run on a 24-core machine gives the
same violation counts as the GitHub run on 4 cores in every pass that can be
compared, so a local layout shows before a push whether GitHub will finish.
Which layout gets stuck is not predictable from the change: `keep`, 8
flip-flops, led to a stuck spot, and adding the readback on top took it out
again. Every chip change is now laid out locally first.

The combined design then passed the whole flow on GitHub: layout in 119
minutes, precheck and the gate-level test.

## The chip around the harts, proven

### The proof

Every protocol proof runs real harts, but stops at the hart's ports: the
host port, the program memory, the hart registers, the queues and the pin
rotation were outside them all, checked only by simulation. `rtl/chip_ind.sv`
proves them, by k-induction, on the chip's own `src/janus_chip.v`.

Each hart is replaced by `rtl/hart_free.v`, whose outputs are free on every
tick, so the claims hold whatever the harts do. It keeps one thing of the
real hart: `pc_sel` is always the one-hot of `pc`, as `janus_hart.v` sets
both from the same register. The free Yosys frontend has no hierarchical
references, so `rtl/gen_chip_taps.py` writes a copy of the chip with output
ports added that carry internal signals out. Every edit is an insertion; the
script stops unless every character of the source survives in order.

A monitor watches the host's three pins through two flops, as any receiver
on `clk` must, and knows only SPI mode 0 and the frame formats in the header
of `src/janus_chip.v`. From those it predicts what each frame must do and
what the chip must send back. Two numbers are free: W, the program word
watched, and U, the hart whose registers and queues are watched, so the
claims cover every word and both harts. One entry of each of U's queues,
chosen freely, is followed from the tick it is queued to the tick it leaves.

Claims:

- PROG: a program word changes only through a `10` frame addressed to it,
  two ticks after its last byte, and then holds d3 d2 d1 d0.
- REGS: a `2h` frame sets role, address, open-drain mask, rotation or start
  address from its low byte, or hands the hart one configuration write of
  all 16 bits, register 11 as 6. Nothing else changes them; 12 to 15 do
  nothing.
- CTRL: a `30` frame sets run 0, run 1 and loopback; a stopped hart is held
  in reset.
- TX: a `4h` frame queues {ctl, data} unless the queue is full and not
  popped that tick, or cleared that tick. The hart sees a 16-entry FIFO:
  entries in order, `tx_valid` when one waits, its pops and clears taking
  effect on the tick it makes them.
- RX: every byte a hart hands over enters its queue in order, one a tick,
  oldest first. The second lane's byte waits a tick, as does a main-lane
  byte that finds one waiting; a second-lane byte that comes with it has no
  room and is lost. A full queue or a lost byte sets the sticky overflow
  flag. A `5h` frame returns the next entry for each byte
  after the first, or 0 if there is none, and an entry leaves only once it
  has been sent.
- READ: `6h` returns the violation count, then the flags; `7h` the pc, then
  {role, 00, state} and the program word at the pc, all taken on one tick;
  any other frame returns 0. MISO holds each bit across the host's SCK rise.
- PINS: hart pin i is chip pin i + rotation, both ways; a pin is pulled low
  for a 0, driven high for a 1 unless its open-drain bit is set, released
  otherwise; with loopback the harts read what they drive. Each hart fetches
  the program word at its pc.
- OUT: `uo_out` is {0, 0, run 1, run 0, arbitration lost, a violation, data
  waiting, MISO}.

Assumed, the host's rules from the datasheet: SCK holds each level 4 ticks
at least (clk/8); MOSI and CS change only while SCK is low; the chip is reset
only while CS has been high 3 ticks, and CS falls 8 ticks after reset at the
soonest. Nothing is assumed of what the harts do. (The first version
assumed that a hart hands over nothing the tick after a second-lane byte; it
is false, see "The hart's side of the seam" below.)

Further assertions tie the monitor to the chip's frame registers, the ghost
queues to the FIFOs' pointers and memories, and the expected MISO byte to
the shift register, and make the claims inductive. The proof closes at depth
10 in under a minute with Bitwuzla.

### Fix: a read of an empty queue lost the next byte

The harness simulation found it before the solver ran. Each dummy byte of a
`5h` frame returns the head of the queue, taken as the byte before it ends,
and pops the queue as it ends itself. When the queue was empty the chip sent
0, as documented, but if the hart received a byte while that 0 was going
out, the pop at its end took the new byte, which the host never saw. A host
reading while traffic still arrives, as `chip.read(1, 16)` does, lost bytes
without any sign. In the simulation it happened in reads that met an
arriving byte, and every failure began on that tick.

The fix is one flip-flop: `rd_full`, set with each byte taken for the host,
records whether it was an entry, and the pop at the end of the byte happens
only if it was. An empty queue now reads 0 and gives up nothing. With the
fix the same reads come out right and every assertion holds.

Cost at synthesis: one flip-flop and 78 cells, 0.24 % of the area (325,851
to 326,649 square micrometres). Lint gives the same 21 warnings as before.

Laid out locally with the same LibreLane version, PDK and settings as the
Tiny Tapeout action, next to the last layout of the chip before the fix:

| | Before the fix | With `rd_full` |
|---|---|---|
| Utilisation | 32.7 % | 33.0 % |
| Route DRC, Magic DRC, antenna, LVS | 0, 0, 0, 0 | 0, 0, 0, 0 |
| Setup slack, slow corner | 11.42 ns | 12.79 ns |
| Hold slack | 0.104 ns | 0.110 ns |
| Max slew and max cap warnings | 40 and 0 | 47 and 1 |

The layout took 81 minutes.

### Checks

- The proof closes in 35 seconds.
- The harness simulation (`rtl/sim_chip_ind.sh`): 16 runs, 16,000 frames
  of every kind, cut short, run long and garbled, with resets, and 347,676
  MISO bits checked against the monitor; 7 reads met an arriving byte, the
  case of the fix, and all came out right.
- Planted bugs (`rtl/mutate_chip_ind.sh`): 49 of 51 break the proof, 40 of
  them already in simulation. They cover the host port's timing and frame
  decoding, the program memory, every register, both queues, the reads, the
  pins and the outputs, the hart stand-in's one kept rule, and each of the
  host's rules weakened in turn. The two that survive are expected: MOSI
  holds from the tick before SCK rises until SCK falls, so sampling it a
  tick early, or the monitor reading it a tick late, sees the same bit.
- With the fix: chip scenarios 70 of 70 with 1,028 byte checks, the queue
  test, 29 of 29 chip planted bugs, cocotb 6 of 6 and the FPGA tests 5 of 5.

### The netlist is the Verilog

Every proof above is about the Verilog. The chip is made from the netlist
the flow builds from it, after synthesis, placement, the clock tree, hold
buffers and routing. `rtl/equiv_netlist.sh` proves that netlist, the
layout's `final/nl` from a local run with the Tiny Tapeout settings,
equivalent to the Verilog tick for tick. LVS already shows the layout is
that netlist. What is left unchecked is each cell itself: its function is
taken from the library's description of it.

It pairs the state of the two designs and then proves the pairing:

- 3,834 flip-flops and latches in the netlist. 3,824 keep a Verilog name
  on their output net, if not always the register's own: the start register
  is `u1.hart.reset_pc` there, and `rot[0]` is `back[0]`. Both designs go to
  Yosys's JSON, where a net's aliases share bit numbers, so either name finds
  the register.
- 78 Verilog registers synthesis merged into a twin with the same inputs
  (the hart's `pc_r` and `pc`), and 16 it removed as constant. The check
  merges them the same way. 43 unread bits are left free.
- The 10 netlist bits with no name are paired by their values: the two
  designs run side by side from reset on random host traffic and programs.
  Eight are flip-flops that reset to 1, which the netlist keeps inverted
  (`cs_s`, `sel[0]`, the `lose_to` fields); the check rewrites each into the
  same circuit storing the true value.
- A miter then runs both on the same free inputs, and SymbiYosys proves by
  k-induction that every pair and every output agrees on every tick,
  started from any state in which the pairs are equal, as reset leaves them.
  Reset and every input are free throughout. Undefined values are tracked
  as X, and no paired Verilog register is ever X. A wrong pairing cannot
  pass: the proof would fail.

The proof takes 2 minutes, the whole check 6.

#### Finding: an undefined CRC bit

The Verilog reads `crc[c_width - 1]` (`janus_hart.v`, in the CRC update and
in sending a CRC bit). The CRC register has 16 bits and the width field 5,
so for a width of 0 or 17 to 31 the read is undefined. The hart makes it
whenever bit stuffing is on, so also at width 0, the width after reset. The
netlist reads bit (width - 1) modulo 16 there; a check that it reads 0
fails at once. The check therefore uses a copy of the hart that reads
modulo 16 (`janus_hart_defined.v`, made by sed from the source). Any defined
value refines an undefined one, so a netlist equal to the copy implements
the Verilog. Writing the width, or turning stuffing on, restarts the CRC,
so nothing depends on it once a width of 1 to 16 is set. The CAN and USB
programs, the two with a CRC, set it before they turn stuffing on.

The first version of the check assumed a width of 1 to 16 instead. That
ruled out reset, since reset sets the width to 0, and with it every program
that uses no CRC. A planted bug found it: a flip-flop given the wrong reset
value passed. The check now assumes nothing but the equal start.

#### Planted bugs

`rtl/mutate_equiv.sh` plants one bug at a time in the paired netlist: a
logic gate turned into its dual in the next value of the command byte, the
bit count, a hart's pc and its one-hot copy, a CRC bit, an inverted
`lose_to` flip-flop, a receive queue entry, MISO and an output enable; a
program memory latch's write enable; and two reset values, one on an
inverted flip-flop. All 12 break the proof.

### The hart's side of the seam

The chip proof replaces each hart with `rtl/hart_free.v`, whose outputs are
free, and first took two rules of the real hart on trust: `pc_sel` is the
one-hot of `pc`, and the tick after a hart hands over a byte on its second
lane, it hands over nothing. `rtl/hart_seams.sv` puts the real
`janus_hart.v` under the solver with every input free on every tick,
including the instruction word, so any program, host writes, pins and
resets.

The first rule holds. Both outputs are set from the same register, to 0 and
its one-hot at reset, and the proof closes at depth 4 in 5 seconds.
`rtl/mutate_hart_seams.sh` plants 3 bugs (the one-hot a step ahead, reset to
0, `pc` held while the hart is held in reset); all 3 break it.

The second rule is false. The solver found a counterexample in 8 ticks, and
another each time one was ruled out. In every one a witness acts as an
owner. The party table makes party 3 "mine" for the witness, so a program
that names `WITNESS` as the owner of the clock, a lane, or a `set` or `bits`
pin makes the witness drive it:

- A witness that owns a push-pull clock with a dwell of 1 runs a whole
  clocked bit in one tick, so with 1-bit bytes on two lanes it hands over
  two bytes every tick.
- A witness that owns lane 1 drives it, reads back a 0, loses arbitration to
  `lose_to` 0, and as role 0 owns the clock in the same tick; the next byte
  ends a tick later.

Ruling those out in the program is not enough: a byte in progress reads the
fields of the current program word, and the host may rewrite that word
while the hart runs. The solver found that too.

The chip took one byte a tick into the receive queue and held a second-lane
byte for the next tick, so two such ticks in a row went wrong. A byte
handed over while one waited went in ahead of the older one; and a
second-lane byte with it overwrote the one waiting, which was lost without
setting the overflow flag. The datasheet said "A witness never drives a
pin", true only of programs that never make it an owner. No program here
does, and `docs/ISA.md` now says so.

### Fix: the receive queue takes bytes oldest first

The fix is in the chip, so that the chip proof needs nothing of what the
harts do:

```verilog
wire [7:0] rx_din = pending_valid ? pending : push_data;  // the oldest byte first
...
if (pending_valid && direct) begin
    pending <= push_data;
    if (seen_push2) overflow <= 1'b1;
end else if (seen_push2) begin
    pending <= push_data2;
    pending_valid <= 1'b1;
end else pending_valid <= 1'b0;
```

The byte waiting goes in first; a byte handed over with it waits in its
place; a third has no room and sets the sticky overflow flag, as a full
queue does. The chip behaves as before unless a hart hands over a byte the
tick after a second-lane byte, and every case of that the solver found
needs a witness as an owner. The rule stays in `rtl/hart_seams.sv` as a
second task, `lane`, which shows the counterexample (expect FAIL).

The chip proof now assumes nothing of the harts but `pc_sel`, which the
proof above covers. Its RX claim states what the fix does. The harness
simulation's random harts hand over bytes on any tick, both lanes at once
now and then, and the proof fails on the chip before the fix, at depth 2.

Cost at synthesis: 130 square micrometres, 0.04 % (326,649 to 326,779), and
no flip-flop. Lint gives the same 21 warnings.

Laid out locally with the Tiny Tapeout settings, in about 90 minutes, next
to the layout with the first fix alone:

| | With `rd_full` | With this fix too |
|---|---|---|
| Utilisation | 33.0 % | 32.9 % |
| Route DRC, Magic DRC, LVS | 0, 0, 0 | 0, 0, 0 |
| Antenna violations | 0 | 1, at 1.03 times the limit |
| Setup slack, slow corner | 12.79 ns | 12.87 ns |
| Hold slack | 0.110 ns | 0.107 ns |
| Max slew and max cap warnings | 47 and 1 | 56 and 1 |

The antenna violation is on one Metal3 net, 205 against a limit of 200, into
the enables of program memory latches in word 15: not the logic that
changed, but placement and routing moved with it. The flow's antenna repair
left it: 167 nets were over the limit before repair, against 165 in the
layout before, which repair cleared entirely.

### Checks with both fixes

- The chip proof closes in 36 seconds, with no assumption about the
  harts.
- The harness simulation: 16 runs, 16,000 frames and 347,951 MISO bits
  checked; 19 reads met an arriving byte, and 11,783 bytes were lost to a
  full wait, each flagged.
- Planted bugs: 53 of 55 break the chip proof, 45 in simulation. Four new
  ones are in the receive path (the old order, a newer byte not kept, a
  waiting byte dropped, a lost byte not flagged) and one in the monitor. The
  same two survive as before.
- Chip scenarios 70 of 70 with 1,028 byte checks, the queue test, 29 of 29
  chip planted bugs, cocotb 6 of 6, the FPGA tests 5 of 5.
- The new layout's netlist is equivalent to the Verilog: all 3,834
  flip-flops and latches paired, the proof in 3 minutes, the whole check in
  9. All 12 planted netlist bugs break it.

## SWD: a seventh protocol

ARM's Serial Wire Debug, the two-wire port every Cortex-M chip is debugged
through, written as one program for every role (`protocols.swd`). The host
(role C) clocks SWCLK; the target (role T) answers on SWDIO; a witness
follows and logs. 48 instructions, none role-dependent, so it is at the
limit of rule 4 and well inside rule 3.

How it fits:

- Every party reads each host byte off the wire, least significant bit
  first, and treats it as a request exactly when its start bit is 1 and its
  stop bit 0. Anything else (a line reset of 0xFF bytes, the JTAG-to-SWD
  sequence 0x9E 0xE7, idle 0x00) is clocked out and dropped. No instruction
  needs to know the role: the wire decides for everyone.
- After a request come a turnaround, the 3-bit acknowledgement, and on OK
  the data phase: 32 bits and a parity bit from the target on a read, or a
  turnaround and 32 bits and a parity bit from the host on a write. The
  read/write choice is the request's RnW bit, kept in the counter across
  the acknowledgement; the acknowledgement is tested one bit at a time with
  `last`, and every path still clocks all three bits, as a real target sends
  them.
- An acknowledgement whose first bit is 1 but is not OK (0b011, 0b101, or
  0b111, what the pull-up gives when no target answers) makes every hart
  count a violation, with USB's trick of restarting a CRC and testing it.
  So the witness flags a missing or broken target. 0b000 and 0b110 are not
  caught; there was no room for the instructions.

Findings while writing it:

- SWDIO first was push-pull, and the model counted 2 ticks of contention at
  every handover. A hart sees a clock edge two ticks after it happens, so
  the side handing the line over let go two ticks after the other started
  driving. SWDIO is now open-drain: handing over is only releasing, and the
  host never drives in a turnaround, so a real target that starts or stops
  driving inside one meets no contention.
- With a half period of 6 ticks, a target that holds a 0 in the last
  turnaround keeps SWDIO low into the host's next request until it sees the
  new clock edge, 4 ticks late, and the host reads its own 1 as 0 and loses
  arbitration. The program's notes already say the turnaround bits must be
  1; the proof instead covers half periods from 7, where any target bytes
  are safe.

### Checks

- `test_swd.py`, 8 of 8, against independent reference devices in
  `reference.py`: an SWD debug port with IDCODE, CTRL/STAT with power-up
  acknowledgement, SELECT, RDBUFF, ABORT and an access port with posted
  reads, line resets and parity checks; a host that bit-bangs SWD as
  CMSIS-DAP does; and a wire decoder. Janus host against the reference
  target, Janus target against the reference host, a Janus pair with a
  witness read by the decoder, WAIT and FAULT with a retry, a request with
  a bad parity that gets no answer (a violation in every hart, then a line
  reset recovers), and a bad write parity reaching the target.
- 8 bugs planted in the program are all caught by the tests.
- The replay runs all 11 SWD harts on the Verilog tick for tick (782 harts
  in all).

### The proof

`rtl/swd_ind.sv` proves the program by k-induction on three real harts, for
any half period from 7 to 2047 ticks, any load address, and any bytes in all
three queues arriving and leaving at any time: no FIFO is assumed, since
every claim is about the byte a hart took when it took it. The only
assumptions are reset together, an open-drain SWDIO with a pull-up, and
SWCLK reading high until the host first drives it.

The target and the witness follow the host's clock edges, each seen two
ticks after it is driven, and run the same instructions between them. So
the proof compares them with where the host stood two ticks before, its
counts to each clock edge being their waits to see it. The one exception is
a byte that starts from idle: the host leaves its claim and counts to its
first falling edge while the target still waits in its claim, and the target
catches up in the two ticks after it sees the edge. From reset the two run
side by side until that first byte.

Claims: the target and the witness take the host's path, every branch the
same way; each bit is driven by its owner alone and read by all three as the
owner sent it, the bits of the byte it took (FF from an empty queue), least
significant first; a monitor on the two wires reads each bit as SWCLK rises,
with SWDIO steady across the edge; a byte is a request exactly when its start
bit is 1 and its stop bit 0, the read path is taken exactly when RnW is 1, and
the data phase exactly when the acknowledgement is OK; every transaction is
as long as the specification says (a read ends after 38 bits, a write after
38, a WAIT, FAULT or no answer after 5); every hart counts a violation exactly
for an acknowledgement whose first bit is 1 and that is not OK, the same in
all three; no hart loses arbitration; the witness logs every stored byte.

The proof closes at depth 8 in 13 seconds with Bitwuzla. The harness
simulation (`rtl/sim_swd.sh`): 36 runs at half periods from 7 to 217, 6,095
requests, 368 reads, 366 writes, 3,096 transactions ended by WAIT, FAULT or
no answer, 2,250 bad acknowledgements, 7.1 million ticks.

Planted bugs (`rtl/mutate_swd.sh`): 32 of 32 break the proof, 30 already in
simulation: 15 in the program, 11 in the hart and 6 in the proof's own
assumptions and monitor. The first run had two survivors. A read of three
bytes passed, because the claims compared the harts with each other and the
wire but did not fix how long a transaction is; the frame-length claim was
added. And removing the assumption that a queue's head stays until popped
changed nothing, so that assumption was dropped.

Limits: the Janus target answers any well-formed request from its queue, as
a script of responses; it does not check a request's parity or count a line
reset, which a real target does. The host must not send other bytes that
look like a request, which rules out the dormant-state wake-up sequence of
newer debug ports. The park bit is not checked. It has not debugged a real
chip.

## The prescaler only slows a hart down

The protocol proofs above run their harts one tick per clock, and four of
them say "no prescaler" in their limits. `rtl/prescale_ind.sv` proves, on
the hart itself, that a prescaler setting changes nothing but how many
clocks a tick lasts. (The earlier "Prescaler test" checked this by replaying
recorded harts; this covers every program and every input.)

Hart a is the real hart. Hart b is the same hart with its prescaler turned
off and a clock enable added, clocked only on a's ticks: the clocks where
a's prescaler count reaches its setting, and every clock in reset. So b is a
hart with no prescaler, running in a's slow time. `rtl/gen_hart_prescale.py`
makes both copies from `rtl/janus_hart.v` by inserting text only: a port
that carries every register out (602 bits), and in b the enable and an
`1'b0 &&` that turns the prescaler line off. It stops unless every
character of the hart survives in order in each copy, and unless the
prescaler setting is read nowhere but the prescaler line and the debug
outputs, so a hart whose prescaler line is off has no prescaler.

Free on every clock, both harts getting the same: reset, the wires, the
instruction word (so any program, setting the prescaler to any value any
number of times), the queue, the trap and host register writes. Only the
first clock is a power-on reset.

Claims, on every clock:

- every register of a equals b's, but the prescaler's own counter;
- every output of a equals b's, but the five one-clock pulses (queue pop and
  clear, receive push and the witness's two log pulses): a's are b's on the
  clock after a tick and 0 on every other, so each still lasts one clock;
- a's count never passes its setting, and b's stays 0.

Left out of the comparison: the counter, the loop index, the pulses, which
the hart clears on every clock, and 14 working variables that each tick sets
before it reads them and that have no reset value. Leaving those out cannot
hide a difference: one read before it is set would carry into the compared
registers or outputs. The first run failed on exactly that: `fired` started
with different garbage in the two copies.

The proof closes at depth 8 in 24 seconds with Bitwuzla. A cover run shows
the slow case is reached, not ruled out: within 5 clocks of reset a program
has set the prescaler, the hart waits between ticks, moves to its next
instruction on a tick, pops its queue, pushes a byte and drives a pin.

Planted bugs (`rtl/mutate_prescale.sh`): all 9 break it, each with a counterexample:
in the hart, the wires sampled, time counted, the last pin level moved or
a violation counted on clocks between ticks, the receive pulse left on,
the count stepping by two, reset leaving the count; in the proof, the
slow hart ticked on the wrong clock, and pulses compared on every clock.

What this carries to the protocol proofs, in two steps:

1. Proven here: a system of harts with prescaler D is, clock for clock, a
   system of harts with no prescaler clocked on the ticks, provided their
   ticks fall on the same clocks. They do when the harts leave reset
   together and set the prescaler on the same tick, as a program does in its
   set-up.
2. Argued, not machine-checked: a hart with no prescaler reads its setting
   nowhere (the generator checks this), so a `mode div=D` at the start of a
   program only spends one tick writing a register nothing reads. Every
   hart spends that same tick, so the system is the proven program's,
   started one tick later, with the wires free in that tick as on every
   other.

So the protocol proofs hold for a program that sets the prescaler as its
first instruction, which is how `protocols.onewire(div)` sets it for 1-Wire
at its real 1 us timing (`div=24` at 25 MHz).

### Step 2 proven for 1-Wire

1-Wire is the one program here that sets a prescaler, so for it the second
step is now proven, not argued.

`rtl/prove_onewire_div.sh` runs the 1-Wire proof on the program exactly as
`protocols.onewire(24)` makes it: `mode div=24` in front, then the proven
30 words. Two things are checked before the solver starts:

- `rtl/gen_onewire_rom.py 24` stops unless the program is that one extra
  word followed by the proven program, every word and both trap registers
  moved one word higher.
- The harts have their prescaler line turned off, the same one-line change
  the prescaler proof makes, behind the same check that nothing else reads
  the setting.

The harness is `onewire_ind.sv` built with `DIV`. It differs from the plain
proof only at the first word:

- the hart starts there;
- its states are those the plain proof allows at its own first word;
- after it, the prescaler setting reads 24 on every hart.

Every claim of the 1-Wire proof holds. The proof closes by k-induction at
depth 12 in 35 seconds with Bitwuzla.

Planted bugs (`rtl/mutate_onewire_div.sh`): all 5 break it.

- In the hart:
  - the prescaler left on;
  - the `mode` write storing a wrong setting;
  - the `mode` write ignoring the setting.
- In the proof:
  - the setting expected to stay 0;
  - the first word claimed never to run.

With the first step, 1-Wire at its real timing is proven end to end: three
real harts with the prescaler at 24 run, clock for clock, as three
prescaler-free harts clocked on their ticks, and those meet every claim of
the 1-Wire proof.

#### Finding: the argued step has a gap

A trap that fires before the first word runs takes the hart past
`mode div`, and that hart then runs without its prescaler while the others
are slowed. The first word runs on the second tick after reset (the first
is the boot), and a tick on which a trap fires is spent on its jump.

So any program with one of these can lose its prescaler at the start:

- an edge trap, if the wire changes in those first two ticks;
- a hold trap of 2 ticks or fewer.

1-Wire's two hold traps are 130 and 300 ticks, and the proof above covers
it. No other program here sets a prescaler.

## Random programs against the Verilog

The replay (`rtl/run.sh`) checks the hart's Verilog against the Python model
on the programs in this repository. Those programs are written to work, so
they leave most of what a hart can be told to do untried. This checks the
two on programs nobody wrote.

### Method

`rtl/fuzz_vectors.py` draws a random program for one hart:

- 1 to 4 pins, each open-drain or push-pull;
- 6 to 40 words of any instruction, with every `mode` field, timed and
  clocked bits, breaks, `sync` and `free` bits, any owner, claims, loads,
  stores, every branch condition, `choice`, `match` and counters;
- 0 to 2 edge traps and 0 to 2 hold traps.

The hart runs it in any role (A, B or witness) at any address, with 0 to 16
queue entries, sometimes STOP or RESTART, and sometimes an adversary fault.

The other side is no program. A random party holds each pin released, low
or high for random times, at a pace drawn for each pin: glitches of 1 tick,
levels held for hundreds of ticks, or silence. Sometimes it wins a
push-pull pin the hart also drives, so the hart reads a level it is not
driving.

Each program runs 1,000 or 3,000 ticks, and one in a hundred runs 70,000
ticks, enough for a hold count to reach its top. Every program has its own
seed (`seed/index`), so any one can be rebuilt alone.

The recording is in the replay's format, and `rtl/tb_replay.v` demands the
same:

- on every tick: the pins, the violation count and every byte received;
- at the end: the witness log, the prescaler, the arbitration flag and how
  many queue entries are left.

`rtl/fuzz_run.sh` records and replays them, and CI runs 2,000 with a new
seed on every push.

Programs stay inside the rules now in `docs/ISA.md` ("Program rules"):

- a program ends in a jump;
- it sets the CRC width, the clock pin and owner and the error target before
  it needs them;
- it never loads a STOP or RESTART as data;
- it never sends a timed bit on that bit's own `pair` pin.

Outside these rules the model is not defined, or crashes. A draw that
loads a STOP or RESTART as data is thrown away and drawn again.

### Findings

Three differences between the model and the Verilog, in behaviour no
program here reached. The hart is what is proven and what is built, so the
model (and its JavaScript port for Janus Live) was changed to match it:

1. A bit that follows another bit of the same instruction, or a stuff bit,
   starts no sooner than the tick after the one before it ended. The model
   started it on that same tick. They differ only when the bit before ends
   at or past the next edge: an open-drain owner held off by another party,
   or a `sync` bit of 1 or 2 ticks.
2. The stuffing run count has 4 bits and wraps. The model's count did not.
   They differ only after a stuffing error leaves a run past the stuffing
   length.
3. A party that owns neither clocked lane stores only the second lane's
   byte: the receive queue takes one byte a store. The model stored both.
   A witness logs both, in the model and the hart.

After the model changes, every test suite passes: hart 42, 1-Wire 9, CAN 16,
USB 20, adversary 6, SWD 8, and `check_sync`. The replay passes 782 of 782,
and the JavaScript port matches the Python model on all 792 harts.

The check also found three faults of its own, now fixed:

- The bench held the wires at FF in reset, so an idle-low pin looked like a
  falling edge on the first tick. It now holds the first recorded levels, as
  the model does.
- A timed bit sent on its own pair pin is overwritten by its complement.
  This is now a program rule.
- The first planted-bug run showed what the bench did not look at:
  - Bugs in losing arbitration survived, because nothing checked the
    arbitration flag or the queue at the end of a run. Both are checked now.
  - Every bug in the reset that runs when the host stops a hart survived,
    because the bench reset each hart only once. On the chip the host
    stops and starts harts with their run bits (`rst = !run`).

  With `+twice` the bench now replays each hart a second time after
  stopping it, and the second run must match the model just as the first
  did. `fuzz_run.sh` and the planted-bug run use it.

### Results

- **Programs:** 32,000 random programs (seeds 1 to 8, 4,000 each), 83.8 million
  ticks, each replayed twice. Every program matches the model tick for
  tick. So do all 782 test harts replayed twice.
- **Coverage** (`rtl/coverage.sh`, Verilator line coverage, which counts
  each arm of every `if` and `case`):
  - Of the 486 lines of `rtl/janus_hart.v` with a coverage point, the tests
    miss 8. The random programs reach 4 of those: a keep refill in a
    stream, the plain pop beside it, and both hold counts stopping at 65535.
  - The random programs reach every line the tests reach.
  - The 4 lines nobody reaches cannot be reached:
    - the `default` arms for a `mode` field number, a branch condition and
      a host register address that no instruction or host write uses;
    - line 741. It moves a late edge up to now in a state where line 547
      has already done so. It is dead code, left as it is.
  - Verilator's expression coverage was tried and dropped: it reported
    conditions as never met that a `$display` probe showed were met.
- **Planted bugs** (`rtl/mutate_auto.py`): every simple change at every
  site of the hart's logic, 499 bugs:
  - `==` and `!=`, `&&` and `||`, `1'b0` and `1'b1`, `+` and `-`, `<` and
    `>` swapped;
  - `^` made `|`;
  - a `!` or `~` dropped;
  - an assignment deleted.

  Of the 497 that compile, the test vectors catch 427 and the random
  programs 458. Every bug the tests catch is also caught by the random
  programs. Each of the 39 left was read against the code:
  - 36 cannot change what the hart does:
    - 17 power-on values that reset overwrites before use: the chip keeps a
      hart in reset from power-on until the host sets its run bit;
    - 4 values set again before anything reads them:
      - the CRC and run state, which a program sets before use;
      - a pin's value, read only while the pin is driven;
      - `fire_to` and `partial`;
    - 5 assignments of a value the variable already has: `fired` twice,
      the clock `level` twice, and `run_valid`;
    - 4 stuff-bit flags left set when a bit jumps away: the next `bits`
      clears them before reading;
    - 3 run-count changes that give the same run;
    - the keep counter counting up: it only ever starts at 8, and 4 bits
      reach 0 from 8 in 8 steps either way;
    - the undefined branch condition, 2 bugs.
  - 3 need what the bench cannot make:
    - an adversary fault firing again (2 bugs): its count wraps only
      after 4,096 more bits;
    - a keep count left after losing arbitration (1 bug): it matters
      only if the host queues a byte after the clear, and the bench's
      queue is filled once.

### Limits

- **This is testing, not proof.** It samples programs, and it samples the
  wires.
- **The other side is one random party.** It is not a second hart, so
  timing between two programs is left to the protocol proofs.
- **The queues were fixed.** Queue entries were fixed before the run, so the
  host never added to the transmit queue mid-run. "The host adds to the
  queue mid-run" below lifts this.

## The full check again, on ba26c2c

`rtl/final_check.sh` and the checks before it ran end to end again on
ba26c2c, the design as it now stands. This adds everything since the first
run: the chip proof, SWD, the prescaler and the random programs. The 1-Wire
proof at real timing ran on its own, from the same files, right after.

| | Result |
|---|---|
| Model tests | 42, 9, 16, 20, 8 and 6 pass; the sync checker finds 13 sync bits, none outside the rule |
| Chip scenarios | 70 of 70, 1,028 byte checks; the queue test; cocotb 6 of 6 |
| Hart replay | 782 of 782; again with the prescaler at 7, 782 of 782 |
| Chip planted bugs | 29 of 29 caught |
| Hart planted bugs | 41 of 41 caught, over 5,187,072 replayed ticks |
| Subset proof | passes at `dwell` 4, fails at 3; 29 of 30 bugs, 1 expected survivor; all 13 coverage points |
| UART proof | passes; 37 of 39 bugs, 2 expected survivors; simulation 24 runs clean |
| SPI proof | passes; 55 of 56 bugs, 1 expected survivor; simulation 52 runs clean |
| 1-Wire proof | passes; 59 of 59 bugs; simulation 20 runs clean |
| 1-Wire at real timing | passes; 5 of 5 bugs |
| I2C proof | passes; 52 of 54 bugs, 2 expected survivors; simulation 26 runs clean |
| CAN proof | passes; 43 of 45 bugs, 2 expected survivors; simulation 76 runs clean |
| CAN arbitration proof | passes; 23 of 23 bugs; simulation 75 runs clean, two senders 84 runs clean |
| USB proof | passes; 50 of 51 bugs, 1 expected survivor; simulation 57 runs clean |
| Chip proof | passes; 53 of 55 bugs, 2 expected survivors; simulation 16 runs clean |
| Hart `pc_sel` proof | passes; 3 of 3 bugs; the second-lane rule fails, as expected |
| SWD proof | passes; 32 of 32 bugs; simulation 36 runs clean |
| Prescaler proof | passes, and its cover task; 9 of 9 bugs |
| Random programs | 4,000 (seed 1), each run twice, all match the model |
| Hart coverage | 486 lines; the same 4 missed by both, all unreachable |
| Automatic hart bugs | 458 of 497 caught; 39 left, as in "Random programs against the Verilog" |

## The host adds to the queue mid-run

The replay bench filled each hart's transmit queue once, before the run. On
the chip the host can write to a queue at any time, also after the hart has
emptied or cleared it. The bench now does the same:

- `rtl/gen_vectors.py` records each entry the host adds with the tick it
  arrives on. Between ticks the model's host only adds to a queue, so the
  entries past those the last tick left are new.
- `rtl/tb_replay.v` holds each entry back until its tick. A clear empties
  only the entries that have arrived; those that arrive later stay.
- `rtl/fuzz_vectors.py` adds 1, 2 or 4 batches at random ticks in 3 of every 5
  random programs. The batches come from a random stream of their own,
  so each program, its first queue and its wires are the ones drawn before.
- The replay now takes every test. The two that fill a queue twice, which
  ran only as chip scenarios, are in, and the adversary tests record the
  second, clean frame they queue after the faulty one.
- A new model test, `test_a_byte_queued_after_losing_mid_byte_is_sent`: a
  hart sending a kept byte loses arbitration in the middle of it, finishes
  the byte under its new role on a lane every role owns, and the host
  queues a byte before that byte ends. The new byte must go out whole and
  leave the queue only when its own last bit is out.

### Results

- **Test replay:** 793 of 793 harts, 11 more than before, and 793 of 793
  replayed twice. 76 of them get an entry after tick 0. The JavaScript port
  of Janus Live matches the model on all 793.
- **Random programs:** 32,000 (seeds 1 to 8, 4,000 each), each replayed
  twice, all match the model. 17,889 of them have entries arriving at two or
  more ticks.
- **Coverage:** unchanged, the same 4 unreachable lines.
- **Bugs planted in the bench**, to see that the new queue is exercised:

  | Bug | Test harts that catch it | Random programs (1,000) |
  |---|---|---|
  | a clear also drops entries that arrive later | 1 | 25 |
  | an entry is visible before it arrives | 75 | 48 |
  | an entry is visible a tick late | 75 | 1 |

  The one test hart is the new test; the counts for the other two were
  taken before it was added.
- **Planted hart bugs:** of the same 497, the test vectors catch 430, 3
  more than before, the random programs 458, and the two together 459. 38
  are left: the 36 that cannot change what the hart does, and the 2 that
  need an adversary fault to fire again. The new test catches the one that
  was left from the queue: deleting line 292, so `keep_n` is not cleared
  when the hart loses arbitration. No random program reached that case.

## Hold-out test: LIN

Fixed before any LIN program was written. LIN, the single-wire bus cars use
for switches, lamps and sensors, was not considered when the ISA was
designed. Scope is the frame: a master sends a header (a break, a sync byte
of 0x55 and a protected identifier), and one node sends the response (1 to
8 data bytes and a checksum). Every byte is a UART byte, least significant
bit first, on an open-drain line with a pull-up.

The chip is frozen for tapeout. So, unlike the earlier hold-outs, there is
no stage 2: the program must pass on the chip as it is, and a case it cannot
meet stands as a failure. PASS means rules 1, 3, 4 and 5 above, plus every
case below:

- A Janus master, a Janus slave and a witness exchange frames with 1, 2, 4
  and 8 data bytes. An independent decoder reads every field: a break of at
  least 13 bit times, a delimiter of at least 1, the sync byte, the
  identifier and both its parity bits, the data and the checksum, classic
  and enhanced. The witness counts no violation.
- A Janus master against a reference slave, and a reference master against
  a Janus slave, the same way. A slave answers only the identifier it is
  given, and lets every other frame pass.
- A Janus master with a Janus slave on the same chip, as the master node's
  own slave task, publishing to a reference slave that subscribes.
- A header nobody answers is counted as a violation by the master and the
  witness, and the next frame is clean.
- A break in the middle of a frame aborts it: every node starts again at the
  new header, and that frame is received correctly.
- A reference master 0.5% fast or slow, and a reference slave 1.5% fast or
  slow that leaves a gap before its response and between its bytes, with
  every frame read correctly.
- The real bit rates fit the chip's clock: 19.2, 10.4 and 9.6 kbit/s at 25
  MHz, each within 0.5% using the prescaler.

Out of scope, as the chip cannot do them: computing or checking the
checksum and the identifier's parity bits, which the host does as it does
for a USB token's CRC5. Also out of scope: wake-up, sleep, the diagnostic
transport layer, schedule tables (the host's job), collisions of
event-triggered frames, and the physical layer.

Values taken from the LIN 2.2A specification and ISO 17987, to be checked
against them: a slave detects a break after 11 dominant bit times; the
master's clock is within 0.5% and a synchronised slave's within 1.5%; the
parity bits are P0 = ID0 ^ ID1 ^ ID2 ^ ID4 and P1 = !(ID1 ^ ID3 ^ ID4 ^
ID5); the checksum is the inverted 8-bit sum with carry, over the data
(classic) or over the protected identifier and the data (enhanced).

As for the other seven, the program must then be proven whole in all three
roles at once, with a cover run and planted bugs that break the proof, and
its harts replayed on the Verilog.

### Hold-out result

PASSES every pre-registered case, on the chip as it is. Run
`python test_lin.py`: 11 of 11.

`protocols.lin(bit, div)` is 30 instructions with 2 role-dependent ones (the
`match` that lets a slave step aside, and the `choice` that ends its
response), and two hold traps:

- **11 bit times low is a break.** The trap takes every node to the rest
  of the header from wherever it is, as the standard asks, and no byte is
  ever low that long. The master's own break is one long timed bit that the
  trap cuts short, so all three harts leave it on the same tick.
- **14 bit times high ends the frame.** At that point the loop counter says
  whether the node was still waiting for its identifier or its first
  response byte. If it was, the node counts a violation with the
  restarted-CRC trick from USB, so a header nobody answers is flagged.

A slave's host sets its address register to the protected identifier it
answers. The slave stores every identifier, and becomes a witness for a
frame that isn't its own, logging the response as a subscriber does. So one
chip is a master node with its own slave task (hart 0 the master, hart 1
the slave), or two slaves.

How the cases came out:

| Case | Result |
|---|---|
| Janus master, two slaves and a witness, 1, 2, 4 and 8 bytes, classic and enhanced | the decoder reads every field; no violations |
| Janus master and its slave task against a reference slave that publishes and subscribes | pass |
| Reference master against a Janus slave, which answers only its own identifier | pass |
| A header nobody answers | the master, the witness and the slave that stepped aside each count 1; the next frame is clean |
| A break inside a response | every node starts again; the next frame is clean; the witness counts the cut byte |
| Reference master 0.5% fast or slow; reference slave 1.5% fast or slow, gaps of 2 bit times | pass |
| A 20-bit break | pass |
| 19.2, 10.4 and 9.6 kbit/s at 25 MHz | 14 ticks with `div` 92, 27 with 88, and 12 with 216: +0.006%, +0.035% and +0.006% |

Stress (`python test_lin.py stress`): 30 random runs of each kind at each of
8 bit times from 8 to 127 ticks, 720 in all, are clean. The kinds:

- four frames between Janus nodes;
- a reference master within 0.5%, with a break of 13 to 20 bit times;
- a reference slave within 1.5%, with gaps of 0 to 3 bit times.

At 6 ticks a bit, one run in 90 failed: a reference slave 1.5% off was
misread, as sampling sits only 3 ticks from a bit's edge there.

Planted bugs in the program (`python test_lin.py mutants`): 11 of 11
caught:

- `match` removed;
- `choice` removed;
- arbitration left on;
- a missing response not flagged;
- the response or the identifier stored by the wrong party;
- the break trap at 13 bit times;
- the quiet trap at 9;
- the delimiter checked;
- a 12-bit break;
- a sync byte one pair short.

Findings:

- **A slave finishes the byte it is sending under a break.** A node knows a
  break only after 11 bit times low, but a byte takes 9 to its stop bit. So
  a slave cut off by the master's break always finishes its current byte,
  garbled on the wire, and waits in its stop bit for the line to rise. The
  rest of its response stays queued, and its host has to decide what to send
  next.

  This also meant that `keep`, which keeps a cut-off byte queued, could never
  matter here. A planted bug showed it, and `keep` was taken out. The same
  test first let "arbitration on" survive, because only zeros went out under
  the break; it now sends ones there.
- **A slave must not lose arbitration to the break.** A master's break pulls
  the line under a slave that is sending a 1. With arbitration on, the
  slave would lose its role and its whole queue. The program turns
  arbitration off, as 1-Wire does.
- **Two bugs in the reference devices, found by the stress run before any in
  the program:**
  - the reader waited out the whole stop bit before looking for the next
    start bit, so a slower sender drifted out of step byte by byte;
  - the slave then started its response in the middle of the identifier's
    stop bit.

  Both are fixed. A real receiver hunts for the start bit from mid stop bit.

Limits:

- **The checksum and the parity bits are the host's to compute and check.**
  A slave answers a protected identifier with wrong parity by not answering,
  since it doesn't match. The witness doesn't flag bad parity or a bad
  checksum.
- **One identifier per hart.** A slave hart answers one identifier.
- **No length check.** A response is as long as the slave's queue makes it,
  up to its STOP entry. Listeners don't check the length, which the host
  knows from the cluster's description file.
- **Frame spacing.** The next header must come at least 14 bit times after
  the last byte, and a gap inside a frame must be shorter than that.
- **Wake-up, sleep and event-triggered frames aren't covered.**

Checks:

- **Model:** all other model suites unchanged (43, 9, 16, 20, 8 and 6), and
  `check_sync.py` finds LIN's 4 sync bits inside the rule.
- **Verilog:** the replay runs 826 harts tick for tick, the 33 LIN harts
  among them, all 826 again after a restart, and all 826 with the prescaler
  at 1, 2, 3 and 7.
- **Janus Live:** its JavaScript port matches the model on all 826 harts,
  5.4 million ticks.

### LIN proven whole

`rtl/lin_ind.sv` proves the program by k-induction on three real harts: a
master, a slave and a witness, running LIN's 30 words exactly as the
assembler emits them (`rtl/gen_lin_rom.py` checks the program's shape). It
holds for:

- any bit time from 9 to 127 ticks, which covers the real rates (12 to 31
  ticks through the prescaler);
- any load address;
- any address for the slave;
- any queue entries arriving at any time.

Assumed:

- the harts leave reset together, with the two hold traps set;
- a queue entry stays at its head until it is popped;
- the program's queue rules: the master's queue holds identifiers, and the
  slave's holds only data and STOP entries;
- an open-drain line with a pull-up.

Claims:

- **WIRE.** A monitor that sees only the line, and knows only LIN's framing,
  reads every frame correctly:
  - a break of at least 13 bit times, then a delimiter of at least one;
  - then bytes back to back, every cell exactly one bit time long: the sync
    byte 0x55, the identifier the master took, and the bytes the slave took;
  - every frame has both header bytes, and nothing else ever pulls the line
    low.
- **DATA.** Every byte goes where it should:
  - the master takes one identifier per frame, and only when it has one;
  - the slave stores it, and answers only its own address, with its
    queue's bytes up to a STOP entry or an empty queue;
  - the master stores each byte, and nothing else is taken or stored.
- **VIOL.** A violation is counted exactly at the end of a frame with no
  response byte, and nowhere else. All three harts' counts are always equal.
- **WITNESS.** The witness drives nothing and takes nothing. It logs each
  identifier and response byte on the tick the hart it is for stores it.
- **CLEAN.** No hart loses arbitration, clears a queue, or touches another
  pin.

What makes it inductive:

- **The harts are almost always in step.** Every hart sees the same line
  with the same two-tick lag, so both hold traps fire on the same tick in all
  three. A trap sets every hart's bit edge to that tick. A listener sees a
  `sync` bit two ticks late and takes the owner's edge as its own.

  So the invariant mostly says "these three are the same". The exceptions
  are written out:
  - the two ticks of each `sync` bit;
  - the master's first claim, which the others leave two ticks later;
  - a slave that has finished, or had nothing to send, and has gone back to
    `idle`;
  - one start-up race. If the master starts its first break on exactly the
    tick the others' quiet count reaches 14 bit times, they take the quiet
    trap and join the break one tick later still.
- **Both hold counters are tied to the monitor's own count** of how long the
  line has been at its level. This gives the solver exactly when each trap
  can fire, and that no byte lasts long enough to set one off.

The proof closes at depth 10 in under 3 minutes with Bitwuzla.

Findings while building it:

- **One assumption had to be written down.** A solver counterexample used a
  queue entry with the control value 3, which is neither data, STOP nor
  RESTART; the hart's `choice` passes over it and `load` sends it as data.
  The program's rule is that the slave's queue holds only data and STOP
  entries, and the proof now assumes that.
- **The floor is 9 ticks.** At 8 ticks induction does not close. The
  invariants on where a byte's bits sit on the line no longer hold, and the
  proof makes no claim there. The model tests run clean from 8 ticks.

The harness simulation (`rtl/sim_lin.sh`) runs the same module on random
inputs: 24 runs at bit times from 9 ticks, 1,440 frames (525 answered, 891
unanswered), 3,270 response bytes and 4.3 million ticks, with every
assertion checked on every tick.

Planted bugs (`rtl/mutate_lin.sh`): all 29 break the proof, 26 already in
simulation. They span three places:

- **the program (13):**
  - a 12-bit break;
  - the delimiter held low;
  - a sync byte one pair short;
  - the identifier sent or stored by the wrong party;
  - no address filter;
  - a slave that never stops;
  - the response sent or stored by the wrong party;
  - a missing response not flagged;
  - each hold trap at 8 bit times;
  - arbitration left on;
- **the hart (10):**
  - the pin seen a tick early;
  - `claim` blind to a falling line;
  - `load` taking a wrong byte;
  - a loop that doesn't count down;
  - a bad CRC that counts nothing;
  - a `sync` edge set a tick late;
  - a trap or a `match` that leaves the role;
  - `choice` passing over a STOP;
  - a high line counted as held while a hart pulls it low;
- **the proof's own assumptions and monitor (6):**
  - a bit time of 8;
  - a monitor that wants a 14-bit break, expects sync byte 0x56, or takes
    the identifier from the slave;
  - the master's queue allowed to change before it is taken;
  - the slave's queue allowed to hold RESTART.

One of these breaks the proof only through the invariant that pins the
harts' configuration, not through a claim: arbitration left on. The proof's
master never cuts a response with a break, so arbitration never comes into
play there. The model test with a break cutting a response
(`test_lin.py mutants`) is what catches it.

## Hold-out test: PS/2

Fixed before any PS/2 program was written. PS/2 is the keyboard and mouse
port, and it was not considered when the ISA was designed. It differs from
all eight protocols so far:

- **The device drives the clock** in both directions, though the host is
  the controller.
- **Either side may start.** The device sends when it has a byte. The host
  asks to send by holding the clock low.

Two open-drain lines, CLK and DATA, pulled up:

- **Device to host:** 11 bits, a start bit (0), 8 data bits least
  significant first, an odd parity bit and a stop bit (1). The device
  changes DATA while CLK is high, and the host reads it as CLK falls.
- **Host to device:** the host holds CLK low for at least 100 µs, pulls DATA
  low and lets CLK go. The device then clocks in 8 data bits, the parity bit
  and the stop bit, reading each as CLK rises. It answers with an ACK,
  holding DATA low for an 11th clock.

The chip is frozen, so as for LIN there is no stage 2. PASS means rules 1,
3, 4 and 5 above, plus every case below:

- A Janus device sends to a Janus host, with a witness, bytes including 0x00
  and 0xFF. An independent decoder reads every frame: start bit, data, odd
  parity and stop bit. The clock runs between 10 and 16.7 kHz, each half
  between 30 and 50 µs. The witness counts no violation.
- A Janus host sends to a Janus device the same way. The decoder reads an
  inhibit of at least 100 µs, the data, the parity, the stop bit and the
  device's ACK.
- A Janus host against a reference device, a keyboard that answers a reset
  command (0xFF) with 0xFA and 0xAA. A Janus device against a reference host.
- Both sides with a byte at once: the host wins, and the device's byte is
  sent afterwards, whole.
- A reference device whose clock runs at 10 kHz and at 16.7 kHz, read
  correctly by a Janus host.
- A host-to-device frame with no ACK is counted as a violation by the host.
- The clock fits the chip: 1 µs ticks at 25 MHz through the prescaler.

Out of scope:

- **What the chip cannot do:** the parity bit is computed and checked by the
  host, as it is for SWD.
- **Also left out:**
  - a host cutting off a device's frame part way through;
  - resend requests and the command set;
  - the electrical layer.

Values taken from the IBM PS/2 Technical Reference, as commonly documented,
to be checked against it: a clock of 10 to 16.7 kHz; an inhibit of at least
100 µs; data valid as CLK falls (device to host) and as CLK rises (host to
device); odd parity over the 8 data bits; the ACK on the 11th clock.

As for the other eight, the program must then be proven whole in all three
roles at once, with planted bugs that break the proof, and its harts
replayed on the Verilog.

### Hold-out result

PASSES every pre-registered case, on the chip as it is. Run
`python test_ps2.py`: 10 of 10. `protocols.ps2(half, div)` is 45
instructions, with 2 role-dependent ones: the host's `choice` and the
device's.

Either side can start, from one loop of two short poll bits, about 26 µs in
all:

- **A bit on the clock, the host's:** 0 if it has a byte, holding the clock
  low, and 1 otherwise.
- **A bit on the data line, the device's:** its start bit (0) if it has a
  byte and the clock was high, and 1 otherwise.

Two things move every node out of the loop:

- **A hold trap on the clock low for 104 µs** takes everyone to the host's
  request, so the inhibit lasts over 100 µs.
- **The data line seen low** takes everyone to the device's frame.

The device drives the clock in both directions. The parity bit is the host
software's: a sender's queue holds each byte and then an entry carrying its
parity bit, and a receiver stores each byte and the parity bit it read.

| Case | Result |
|---|---|
| Janus device to Janus host, with a witness, 8 bytes including 0x00 and 0xFF | the decoder reads every frame; clock halves 37 to 45 µs |
| Janus host to Janus device | inhibit of 108 µs; data, parity, stop and ACK read |
| Janus host against a reference keyboard | the reset is answered with 0xFA 0xAA, the LED command with 0xFA, and scan codes arrive |
| Janus device against a reference host | three commands received and ACKed, four scan codes read |
| Both with a byte at once | the host's goes first, then the device's, whole |
| A keyboard at 10 kHz and at 16.7 kHz | read correctly |
| No ACK | the host and the witness each count 1 per byte |
| 1 µs ticks | `div` 24 at 25 MHz |

Stress (`python test_ps2.py stress`): 200 random runs, all clean. They
cover:

- Janus nodes sending both ways at once;
- a Janus host against keyboards at any clock half from 30 to 50 µs;
- a Janus device against a reference host with random gaps.

Planted bugs in the program (`python test_ps2.py mutants`): 12 of 12
caught:

- either `choice` removed;
- the device ignoring a held clock;
- each frame read on the wrong clock edge;
- the request trap at 40 µs or at 300 µs;
- no wait after the ACK;
- a missing ACK not counted;
- a byte stored by the wrong side;
- the ACK sent by the host.

Findings, all while writing the program:

- **A listener lets go of a timed bit's pin.** The device first pulled the
  data line low with `set` and then listened to a poll bit on that same
  line, which released it. The poll bit is now the device's own.
- **A slow poll misses a real keyboard.** The first loop polled every 240
  µs, which is fine between Janus nodes, since they start on the poll. A
  keyboard can start at any moment and reaches its first rising clock edge
  about 35 µs after pulling the data line low. Only the reference keyboard
  showed it. The loop is now about 26 µs.
- **A device holds the data line low to the end of the ACK's clock.** The
  host went back to `idle` while it was still low, and took the ACK for a
  start bit. It now waits 64 µs, longer than any clock half.
- **One bug in a reference device:** the reference host looked for the
  device's first falling edge while its own inhibit still held the clock
  low. It is fixed.

Limits:

- the parity bit is the host software's to compute and check;
- a host cutting off a device's frame, resends and the command set are not
  covered.

Checks: every other model suite is unchanged, and `check_sync.py` finds
PS/2's one `sync` bit inside the rule. The replay runs 848 harts on the
Verilog tick for tick, PS/2's 22 among them. All 848 also pass after a
restart and with the prescaler at 1, 2, 3 and 7, and the JavaScript port
matches on all 848.

### PS/2 proven whole

`rtl/ps2_ind.sv` proves the program by k-induction on three real harts: a
host, a device and a witness, running PS/2's 45 words exactly as the
assembler emits them (`rtl/gen_ps2_rom.py` checks the program's shape). It
holds for:

- any load address;
- any queue entries arriving at any time, on both sides;
- anything on the two pins the program does not use.

The program's timings are fixed numbers of 1 µs ticks: a clock half of 36,
poll bits of 8, the request trap at 104 and the wait after the ACK of 64.

Assumed:

- the harts leave reset together, with the request trap set;
- an entry stays at the head of the host's queue until it is popped (the
  device's queue may change at any time);
- the program's queue rule: data entries only;
- two open-drain lines with pull-ups.

Claims:

- **WIRE.** A monitor that sees only the two lines, and knows only PS/2's
  framing, reads every frame correctly:
  - a device-to-host frame is 11 bits read as the clock falls: a start bit
    (0), the byte the device took, the parity bit it took, a stop bit (1);
  - a host-to-device frame follows a clock low for at least 100 µs with the
    data line low as the clock rises, then 10 bits read as the clock rises
    (the byte and parity bit the host took, a stop bit) and the device's ACK
    (0) on the 11th;
  - every clock half inside a frame lasts 30 to 50 µs.
- **DATA.** Each side stores the byte the other took, then an entry with the
  parity bit it read in bit 7. Each takes from its queue exactly what it
  sends: a byte, then its parity entry.
- **WITNESS.** The witness drives nothing and takes nothing. It logs each
  entry on the tick the receiver stores it.
- **CLEAN.** No hart counts a violation, loses arbitration, clears a queue
  or touches another pin.

What makes it inductive:

- **The host and the device go round the polling loop together.** From one
  data-line poll bit to the next takes each of them exactly 18 ticks, whatever
  their queues hold: the host's way round is a tick longer to its clock poll
  when it has a byte and a tick shorter after it. So the gap between their
  poll bits never changes while the bus is idle. A device frame or reset
  leaves it at 0, and a host frame at 0 or 1. The invariant gives each hart's
  place in the loop as ticks since its last data poll and keeps the gap in
  that set. With it, the device always sees the host's inhibit before its
  clock poll, and the host always sees the device's start bit. Neither side
  can start a byte the other misses, and they never collide.
- **The witness drifts.** Its loop is 18 or 19 ticks, so it can be anywhere.
  At a device frame's start it either has seen the start bit and is on its
  way in, or missed it in its last poll and will see it in the next. The
  invariant states which, by the ticks since the start bit began. Either way
  it is waiting for the clock before the device's first fall, about 44 ticks
  after the start bit.
- **In a frame the three are in step.** The device counts each clock half;
  the host and the witness wait to see each edge, at the same word and bit.
  The device's count plus how long the clock has held its level is fixed
  for each word and state. The hold counter is tied to the monitor's count
  too, so the request trap fires only after the host's inhibit has lasted 104
  ticks, and never in a frame.
- **Each hart's receive register holds the frame's bits so far**, the newest
  on top, and each sender drives the current bit with the rest still to
  send. The monitor's bits are the frame's bits for the edges it has seen.

The proof closes at depth 10 in about a minute with Bitwuzla.

Findings while building it:

- **No collision, by timing alone.** The host's inhibit and the device's
  start bit would race only if the device polled the clock several ticks
  ahead of the host. The 18-tick loop rules that out, so the program never
  needs to settle a collision. The model's "both at once" test starts both
  sides together; the proof covers every arrival time.
- **A Yosys quirk.** Inside a harness function, a `case` item that lists
  several labels is misread by Yosys and read correctly by iverilog. The
  simulation passed and the solver failed a true assertion. Those functions
  are now chains of tests.
- **One assumption was not needed.** The proof first assumed, as LIN's
  does, that each side's queue keeps its head until popped. A planted bug
  that dropped the rule for the device's queue left the proof passing: the
  device reads its queue only on the tick it takes an entry, and the proof
  checks what it took then. The host needs the rule, since it decides to
  inhibit on seeing a byte and takes it only later, in the request. The proof
  now assumes it for the host alone.
- **Twelve-bit sums wrap.** A clock count plus a level count can wrap to the
  expected value from an unreachable state, so each such check now bounds
  the level count too.

The harness simulation (`rtl/sim_ps2.sh`) runs the same module on random
inputs: 24 runs, 396 bytes from the device and 564 from the host, nearly a
million ticks, with every assertion checked on every tick.

Planted bugs (`rtl/mutate_ps2.sh`): all 21 break the proof, 20 already in
simulation. They span three places:

- **the program (10):**
  - the device starting without looking at the clock;
  - the parity bit sent from no queue entry;
  - the device's byte stored by the device;
  - a device byte one bit short, or sent on clock halves of 24 µs;
  - the stop bit 0, or the ACK 1;
  - a host frame read as the clock falls;
  - the clock owned by the host;
  - an inhibit of 60 µs;
- **the hart (5):**
  - the pin seen a tick early;
  - `load` taking a wrong byte;
  - a clock low half 8 ticks short;
  - a rising edge that samples nothing;
  - a high line counted as held;
- **the proof's own assumptions and monitor (6):**
  - the host's queue allowed to change before it is taken;
  - a monitor that wants an inhibit of 110 µs, expects the parity bit
    inverted, wants clock halves of 40 µs, or expects a host frame's stop
    bit 0 or its ACK 1.

## The hart bugs nothing catches, settled by proof

Of the 497 hart bugs `rtl/mutate_auto.py` plants, the test vectors and the
random programs catch 459. "Random programs against the Verilog" read the
other 38 against the code and called 36 of them harmless. Reading is not
proof, so each one now goes through a formal equivalence check.

Claim: for each of the 38, either the changed hart does what the real one
does, for all time, or there is a trace where they differ.

`rtl/hart_equiv.sv` puts the real hart and the changed one side by side, both
written from `rtl/janus_hart.v` by `rtl/equiv_hart.py` with output ports added
that carry each register out. Every line of the source is kept. All inputs
are shared and free on every tick:

- the wires in, the open-drain mask, the role, the start address and the
  address register;
- the transmit queue's head;
- the host's configuration writes, including the fault register;
- a reset at any time after the first.

The program is any 64 words. It may change only while the hart is held in
reset, which is the chip's rule for loading. Power-on comes at step 0, then
reset at step 1, as the chip holds a hart until its run bit is set.

The miter claims, on every tick, that the outputs the chip reads are equal:

- `oe`, and `ov` on the pins `oe` drives;
- `pc` and `pc_sel`;
- the queue strobes;
- `push_data` with a push, and `push_data2` with a second-lane push;
- `violations`, `arb_lost`, the state and the role.

To make the claim inductive, the registers must be equal too, except where
one is dead, that is, written before it is next read:

- `prev` and the push data registers are always dead;
- `seen` is dead outside SETTLE;
- `val` is live in SYNC, and for the bit's owner in EDGE, MID and SETTLE;
- `cur_mine`, `inserted` and `src_eff` are dead outside a timed bit;
- `stuff_bit` is dead unless a stuff bit is pending;
- `cnt` is dead outside the two clocked states that count;
- `c_rs_pin` is dead while resync is off;
- `ov_r` is dead on a pin that is not driven;
- the stuffing run is dead while stuffing is off; while it is on, a run that
  is not valid counts as a run of 0.

Each copy also meets a few facts on its own that a hart can only break from
a state it never reaches. A hart is never in POST or the clocked TOP state
between ticks. The owner of a timed bit drives its pin from EDGE on. In
SYNC the hart is not the owner. A pending stuff bit means the run is valid.

The real hart against itself is proven equal. That checks the list of dead
registers: one that is called dead but read would fail it. Building it found
two faults in the miter itself:

- the program first came from a free instruction word on every tick, and
  the solver changed it in the middle of a bit;
- a bounded search first counted any failed register claim as a difference.
  Now only the outputs count.

Each bug runs k-induction at depth 4. If that fails, a bounded search of 24
ticks looks for an output that differs. The whole set takes about 6 minutes.

### Results

- **34 proven equal**, so they cannot change what the chip does:
  - 16 power-on values that reset overwrites, or that stay dead until
    written;
  - two changes to `fired` inside `fire`, which nothing reads after it, and
    `fire_to`, which is read only when a trap sets it;
  - the keep counter counting up. It is proven with its own relation: the
    changed count is the real one negated, as 8 reaches 0 in 8 steps either
    way;
  - 3 changes to the run state when stuffing is set up, and `run_valid` set
    again when a stuff bit ends;
  - `ov` left set by reset, which matters only on a driven pin;
  - `partial` cleared again in the clocked gap;
  - the clock `level` left as it is, twice: it still holds the value set
    when the waiting state was entered;
  - 4 stuff-bit flags left set when a bit jumps away;
  - the pc step on an undefined opcode, 2 bugs, proven under the assumption
    that every word has a defined opcode, 0 to 9. The assembler writes no
    other.
- **4 differ, each with a trace:**
  - power-on not setting the state and the role (line 444). While the hart
    is held after power-on, the host's debug frame shows a state and role
    that are not yet set. From the first reset on, the two are the same.
  - reset not clearing the CRC and the run state (line 479). A program
    starts a CRC, the host resets the hart, and the next program checks a
    CRC it never started. The real hart sees 0, the changed one the old
    CRC, and counts a violation.
  - the adversary fault staying armed after it fires (line 749, 2 bugs).
    Once the fault fires, the host rewrites the fault register while the
    hart runs, and the changed hart fires again on the next owned bit. It
    would also fire again once its count wraps, after 4,096 more owned bits.

None of the four is a bug in the hart; each is a bug planted in it that the
replays cannot see. The replays read the debug frame only while a hart runs,
never start a CRC in one program and check it in the next, and never
rewrite the fault register mid-run. The earlier reading had two of these
wrong: lines 444 and 479 were among the 36 called harmless.

A sample of the bugs the replays do catch shows that the miter can see a
difference: every 16th of the 459, 29 bugs. None is proven equal, and each
gives a trace where an output differs within 8 ticks.

So every one of the 497 hart bugs that compile is accounted for. 459 are
caught by the replays, 34 are proven unable to change what the chip does,
and 4 differ only in ways the replays never exercise.

### Limits

- **Two copies of one hart, not the chip.** The miter takes the hart's
  inputs free, within the chip's rules for power-on, reset and loading. The
  chip proof shows the chip around the harts keeps those rules.
- **Two of the 34 need an assumption:** every instruction word has a defined
  opcode.
- **The 4 differences are bounded traces.** They show the bugs can be seen.
  They do not say what else the bugs do.

## Tapeout runs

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
2c57a0c it passed the full flow on GitHub, layout in 3 h 24 min. The chip has
not changed since.
