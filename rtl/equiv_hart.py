"""Prove the planted hart bugs nothing catches harmless, or show they are not.

mutate_auto.py plants 497 bugs in janus_hart.v; the test vectors and the
random programs catch 459. For each of the other 38 this runs hart_equiv.sv,
the real hart against the changed one, by k-induction:
    EQUAL     proven: every output the chip reads is the same, for all time;
    DIFFERS   a trace where an output differs, found by a bounded search;
    UNPROVEN  neither, within the depths below.
First it runs the real hart against itself, which must be EQUAL: that checks
the list of dead registers in hart_equiv.sv. Then a sample of bugs the
replays do catch, which must not be EQUAL: that checks the miter can see a
difference.

Run in WSL from rtl/:  python3 equiv_hart.py [survivors|caught|all] [name ...]
"""
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys

import mutate_auto

HOME = os.path.expanduser("~")
OUT = os.path.join(HOME, "janus-tools", "build", "equiv_hart")
TOOLS = os.path.join(HOME, "oss-cad-suite", "bin")
os.environ["PATH"] = TOOLS + os.pathsep + os.environ["PATH"]
PROVE_DEPTH, BMC_DEPTH = 4, 24
WORKERS = 3                     # each run holds two harts; WSL has 7 GB

# Every register of the hart, carried out of each copy on a q_ port.
STATE = [
    ("oe_r", 4), ("ov_r", 4), ("push_data_r", 8), ("push_data2_r", 8), ("violations_r", 8),
    ("pc_r", 6), ("tx_pop_r", 1), ("tx_clear_r", 1), ("rx_push_r", 1), ("seen_push_r", 1),
    ("seen_push2_r", 1), ("arb_lost_r", 1),
    ("cfg0", 16), ("cfg1", 16), ("cfg2", 16), ("cfg3", 16), ("cfg4", 16), ("cfg5", 16),
    ("cfg6", 16),
    ("c_msb", 1), ("c_rs_en", 1), ("c_cpol", 1), ("c_cpha", 1), ("c_l2_en", 1),
    ("c_rs_pin", 2), ("c_clk", 2), ("c_l2_pin", 2), ("c_stuff", 4), ("c_poly", 16),
    ("c_width", 5), ("c_err", 6), ("c_lose", 2), ("c_clk_own", 2), ("c_l2_own", 2),
    ("c_div", 8), ("div_cnt", 8), ("c_ones", 1), ("c_init1", 1), ("c_pair_en", 1),
    ("c_nrzi", 1), ("c_brk_en", 1), ("c_pair", 2), ("c_resid", 16), ("c_brk", 6),
    ("c_xor", 16), ("f_cnt", 12), ("f_armed", 1), ("faulty", 1),
    ("s", 4), ("s1", 4), ("pin", 4), ("prev", 4), ("armed", 4), ("role", 2), ("tx", 8),
    ("rx0", 8), ("rx1", 8), ("count", 8), ("keep_n", 4), ("last", 1), ("seen", 1),
    ("val", 1), ("cur_mine", 1), ("inserted", 1), ("stuff_bit", 1), ("run_valid", 1),
    ("run_val", 1), ("k", 4), ("run_len", 4), ("partial", 1), ("now", 12), ("edge_t", 12),
    ("last_fall", 12), ("crc", 16), ("held0", 16), ("held1", 16), ("lf_valid", 1),
    ("cnt", 11), ("src_eff", 2), ("level", 1),
]
# Compared in hart_equiv.sv on their own terms, not outright.
SPECIAL = {"prev", "push_data_r", "push_data2_r", "seen", "val", "cur_mine", "inserted",
           "src_eff", "stuff_bit", "cnt", "c_rs_pin", "oe_r", "ov_r", "run_valid",
           "run_len", "run_val", "keep_n", "level"}

# The 38 survivors: (line, change, defines, what is expected, why).
SURVIVORS = [
    (256, "1'b1 to 1'b0", "", "EQUAL", "fired is read only before fire() runs"),
    (256, "assignment deleted", "", "EQUAL", "fired is already 1 when fire() runs"),
    (273, "- to +", "KEEP_NEG", "EQUAL", "the keep counter starts at 8 and reaches 0 in 8 steps either way"),
    (410, "assignment deleted", "", "EQUAL", "a run that is not valid counts from 1 whatever its length"),
    (411, "1'b0 to 1'b1", "", "EQUAL", "a valid run of length 0 counts from 1 too"),
    (411, "assignment deleted", "", "EQUAL", "the run length is 0, so validity does not matter"),
] + [(n, "assignment deleted", "", "DIFFERS" if n == 444 else "EQUAL",
      "while held after power-on, the debug frame shows state and role not yet set" if n == 444
      else "power-on value reset overwrites or a dead register") for n in range(440, 457)] + [
    (471, "assignment deleted", "", "EQUAL", "ov counts only on a driven pin, and reset releases all"),
    (479, "assignment deleted", "", "DIFFERS", "a CRC check before any CRC is started sees the last run's"),
    (508, "assignment deleted", "", "EQUAL", "fire_to is read only when a trap sets it"),
    (633, "1'b1 to 1'b0", "DEFINED_OPS", "EQUAL", "opcodes 10 to 15 are not defined"),
    (633, "+ to -", "DEFINED_OPS", "EQUAL", "opcodes 10 to 15 are not defined"),
    (650, "assignment deleted", "", "EQUAL", "every way out of the gap sets partial again"),
    (686, "assignment deleted", "", "EQUAL", "level still holds the value set on entry"),
    (711, "assignment deleted", "", "EQUAL", "level still holds the value set on entry"),
    (749, "1'b0 to 1'b1", "", "DIFFERS", "the fault fires again: its count wraps, or the host rewrites it"),
    (749, "assignment deleted", "", "DIFFERS", "the fault fires again: its count wraps, or the host rewrites it"),
    (773, "1'b0 to 1'b1", "", "EQUAL", "the next bits clears inserted before it is read"),
    (773, "assignment deleted", "", "EQUAL", "the next bits clears inserted before it is read"),
    (809, "1'b0 to 1'b1", "", "EQUAL", "the next bits clears inserted before it is read"),
    (809, "assignment deleted", "", "EQUAL", "the next bits clears inserted before it is read"),
    (814, "assignment deleted", "", "EQUAL", "run_valid is already 1 when a stuff bit ends"),
]
NO_COMPILE = {(571, "assignment deleted"), (633, "assignment deleted")}
CAUGHT_EVERY = 16               # the sample of caught bugs: every 16th


def with_ports(text, module):
    """The hart's source with every register carried out on a q_ port."""
    text = text.replace("module janus_hart (", f"module {module} (", 1)
    end = "    output            dbg_clean\n`endif"
    assert end in text
    ports = ",\n".join(f"    output [{w - 1}:0] q_{n}" for n, w in STATE)
    text = text.replace(end, "    output            dbg_clean,\n" + ports + "\n`endif", 1)
    cut = text.rindex("endmodule")
    assigns = "".join(f"    assign q_{n} = {n};\n" for n, _ in STATE)
    return text[:cut] + "`ifdef FORMAL\n" + assigns + "`endif\n" + text[cut:]


def ports_vh():
    wires = "".join(f"    wire [{w - 1}:0] q_{n}_g, q_{n}_m;\n" for n, w in STATE)
    conns = ", ".join(f".q_{n}(q_{n}_``x)" for n, _ in STATE)
    equal = " ".join(f"assert (q_{n}_g == q_{n}_m);" for n, _ in STATE if n not in SPECIAL)
    return wires + f"`define Q_PORTS(x) {conns}\n`define ST_EQUAL {equal}\n"


def sby(defines, mode, depth):
    lines = "\n".join(f"read -define {d}" for d in defines.split() if d)
    return f"""[options]
mode {mode}
depth {depth}
timeout 3000

[engines]
smtbmc bitwuzla

[script]
read -define FORMAL
{lines}
read -formal hart_g.v
read -formal hart_m.v
read -formal hart_equiv.sv
prep -top hart_equiv

[files]
hart_g.v
hart_m.v
hart_equiv.sv
hart_equiv_ports.vh
"""


def run_sby(d, name):
    r = subprocess.run(["sby", "-f", name], cwd=d, capture_output=True, text=True)
    status = os.path.join(d, name[:-4], "status")
    word = open(status).read().split()[0] if os.path.exists(status) else "ERROR"
    step = None
    for line in r.stdout.splitlines():
        hit = re.search(r"Checking assertions in step (\d+)", line)
        if hit:
            step = int(hit.group(1))
    return word, step, r.stdout


def one(case):
    tag, text, defines = case
    d = os.path.join(OUT, tag)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    src = open("janus_hart.v").read()
    open(os.path.join(d, "hart_g.v"), "w").write(with_ports(src, "janus_hart_g"))
    open(os.path.join(d, "hart_m.v"), "w").write(with_ports(text, "janus_hart_m"))
    open(os.path.join(d, "hart_equiv_ports.vh"), "w").write(ports_vh())
    shutil.copy("hart_equiv.sv", d)
    open(os.path.join(d, "prove.sby"), "w").write(sby(defines, "prove", PROVE_DEPTH))
    word, _, _ = run_sby(d, "prove.sby")
    if word == "PASS":
        return tag, "EQUAL", ""
    if word not in ("FAIL", "UNKNOWN"):
        return tag, "ERROR", word
    if os.environ.get("EQUIV_NO_BMC"):
        return tag, "UNPROVEN", "induction fails; no search run"
    open(os.path.join(d, "bmc.sby"), "w").write(sby(defines + " OUT_ONLY", "bmc", BMC_DEPTH))
    word, step, log = run_sby(d, "bmc.sby")
    if word == "FAIL":
        miter = open("hart_equiv.sv").read().split("\n")
        lines = sorted({int(n) for n in re.findall(r"failed assertion .*hart_equiv\.sv:(\d+)\.", log)})
        what = "; ".join(re.sub(r".*assert \((.*)\);.*", r"\1", miter[n - 1]).strip() for n in lines)
        return tag, "DIFFERS", f"step {step}: {what}"[:44]
    return tag, "UNPROVEN", f"no difference in {BMC_DEPTH} steps; induction fails"


def main():
    what = sys.argv[1] if len(sys.argv) > 1 else "all"
    only = set(sys.argv[2:])
    src_lines = open("janus_hart.v").read().split("\n")
    every = list(mutate_auto.mutants(src_lines))
    cases, expect = [], {}

    def mutant_text(n, change):
        hits = [new for k, name, new in every if k + 1 == n and name == change]
        assert len(hits) == 1, (n, change, len(hits))
        return "\n".join(src_lines[:n - 1] + [hits[0]] + src_lines[n:])

    if what in ("survivors", "all"):
        cases.append(("real", "\n".join(src_lines), ""))
        expect["real"] = ("EQUAL", "the real hart against itself")
        for n, change, defines, want, why in SURVIVORS:
            tag = f"s{n}_{re.sub(r'[^a-z0-9]+', '_', change.lower()).strip('_')}"
            cases.append((tag, mutant_text(n, change), defines))
            expect[tag] = (want, why)
    if what in ("caught", "all"):
        left = {(n, c) for n, c, *_ in SURVIVORS} | NO_COMPILE
        caught = [(k + 1, name) for k, name, _ in every if (k + 1, name) not in left]
        for n, change in caught[::CAUGHT_EVERY]:
            hits = [i for i, (k, name, _) in enumerate(every) if k + 1 == n and name == change]
            tag = f"c{n}_{re.sub(r'[^a-z0-9]+', '_', change.lower()).strip('_')}"
            text = "\n".join(src_lines[:n - 1] + [every[hits[0]][2]] + src_lines[n:])
            cases.append((tag, text, ""))
            expect[tag] = ("DIFFERS", "caught by the replays")
    if only:
        cases = [c for c in cases if c[0] in only]

    os.makedirs(OUT, exist_ok=True)
    tally = {}
    with concurrent.futures.ThreadPoolExecutor(WORKERS) as pool:
        for tag, got, note in pool.map(one, cases):
            want, why = expect[tag]
            ok = got == want or (want == "DIFFERS" and got == "UNPROVEN" and tag.startswith("c"))
            mark = "as expected" if got == want else ("weak" if ok else "UNEXPECTED")
            tally[mark] = tally.get(mark, 0) + 1
            print(f"{tag:<28} {got:<9} {note:<44} {mark}: {why}", flush=True)
    print("summary: " + ", ".join(f"{v} {k}" for k, v in sorted(tally.items())))


if __name__ == "__main__":
    main()
