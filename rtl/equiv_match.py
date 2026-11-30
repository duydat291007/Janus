"""Pair the state of a gate-level netlist with the state of the Verilog it
was built from, for rtl/equiv_netlist.sh. Usage, in its working folder:

  python3 equiv_match.py names    gold.json gate.json   -> sim_gold.json sim_gate.json
  python3 equiv_match.py pair     gold.json gate.json sim.txt -> gold_c.json gate_c.json

Both inputs are written by Yosys: gold.json the Verilog, flattened with every
wire name kept; gate.json the netlist, each cell built from the library. A
net's aliases share bit numbers there, so a flip-flop the netlist names after
any wire it drives (u1.hart.reset_pc for the register u1.start) still finds
its register.

Most state pairs by name. The rest is of four kinds:
  - netlist flip-flops with no name: those that reset to 1, kept inverted;
  - Verilog registers synthesis merged into another, being equal every tick
    (the hart's pc_r and pc);
  - Verilog registers that never change (oe[7:4]), which synthesis removed;
  - Verilog registers nothing reads.
"names" writes copies of both designs with a name on each unpaired bit, for
equiv_netlist.sh to simulate side by side from reset. "pair" reads the
simulation's values and pairs each unpaired netlist bit with the Verilog bit
it always equals, or always differs from; each merged register with its
twin; each constant with its constant. It only proposes: the proof then
shows every pair holds on every tick, so a wrong guess fails, never passes.

gold_c.json and gate_c.json keep, of all wire names, the ports and one name
s<n> per pair, the same on both sides, so equiv_make matches those alone.
"""
import json
import re
import sys

TOP = "tt_um_duydat291007_janus"


def load(path):
    with open(path) as f:
        return json.load(f)


def save(path, design):
    with open(path, "w") as f:
        json.dump(design, f)


def bit_names(mod):
    """bit number -> every name for it: name[i], and the bare name of a 1-bit wire."""
    out = {}
    for name, n in mod["netnames"].items():
        bits, off, upto = n["bits"], n.get("offset", 0), n.get("upto", 0)
        for k, b in enumerate(bits):
            if isinstance(b, int):
                out.setdefault(b, []).append(f"{name}[{off + (len(bits) - 1 - k if upto else k)}]")
                if len(bits) == 1:
                    out[b].append(name)
    return out


def state_bits(mod):
    """Q bit -> (cell name, index in the cell, reset value '0'/'1' or None)."""
    out = {}
    for cname, c in mod["cells"].items():
        if "Q" not in c["connections"] or not re.search(r"dff|DFF|dlatch|DLATCH", c["type"]):
            continue
        rv = c.get("parameters", {}).get("ARST_VALUE")
        rv = rv[::-1] if isinstance(rv, str) else None          # LSB first
        m = re.match(r"\$_DFF_[PN][PN]([01])_$", c["type"])
        for k, b in enumerate(c["connections"]["Q"]):
            if isinstance(b, int):
                out[b] = (cname, k, rv[k] if rv else (m.group(1) if m else None))
    return out


def fanout(mod):
    """bit number -> number of cell inputs and output ports it reaches."""
    n = {}
    for c in mod["cells"].values():
        dirs = c.get("port_directions", {})
        for p, bits in c["connections"].items():
            if dirs.get(p) == "input":
                for b in bits:
                    if isinstance(b, int):
                        n[b] = n.get(b, 0) + 1
    for p in mod["ports"].values():
        if p["direction"] == "output":
            for b in p["bits"]:
                if isinstance(b, int):
                    n[b] = n.get(b, 0) + 1
    return n


def name_pairs(gold, gate):
    gnames, tnames = bit_names(gold), bit_names(gate)
    by_name = {}
    for b, ns in gnames.items():
        for n in ns:
            by_name.setdefault(n, b)
    gstate, tstate = state_bits(gold), state_bits(gate)
    pairs = {}
    for tb in tstate:
        for n in tnames.get(tb, []):
            if n.startswith("$") or ".IQ" in n:
                continue
            gb = by_name.get(n)
            if gb is not None and gb in gstate:
                pairs[tb] = gb
                break
    left_gate = [tb for tb in tstate if tb not in pairs]
    used = set(pairs.values())
    left_gold = [gb for gb in gstate if gb not in used]
    return pairs, left_gate, left_gold, gstate, tstate


def support(mod, q, state, key, limit=200000):
    """What the D input of the state bit q depends on, through logic: a set of
    key(state bit) for the state bits reached, ("self",) for q itself, and
    ("port", name, index) for input ports. Bits with no key are left out."""
    drv = mod.setdefault("_drv", None)
    if drv is None:
        drv = {}
        for c in mod["cells"].values():
            dirs = c.get("port_directions", {})
            for p, bits in c["connections"].items():
                if dirs.get(p) == "output":
                    for b in bits:
                        if isinstance(b, int):
                            drv[b] = c
        mod["_drv"] = drv
        mod["_port"] = {b: (n, k) for n, p in mod["ports"].items() if p["direction"] == "input"
                        for k, b in enumerate(p["bits"]) if isinstance(b, int)}
    cell = mod["cells"][state[q][0]]
    con = cell["connections"]
    start = [con[p][state[q][1]] for p in ("D", "EN", "E") if p in con and len(con[p]) > state[q][1]]
    out, seen, todo, n = set(), set(), list(start), 0
    while todo and n < limit:
        b = todo.pop()
        n += 1
        if not isinstance(b, int) or b in seen:
            continue
        seen.add(b)
        if b == q:
            out.add(("self",))
        elif b in state:
            k = key(b)
            if k:
                out.add(k)
        elif b in mod["_port"]:
            out.add(("port",) + mod["_port"][b])
        elif b in drv:
            c = drv[b]
            for p, bits in c["connections"].items():
                if c.get("port_directions", {}).get(p) == "input":
                    todo.extend(bits)
    return out


def strip_names(mod, keep):
    """Remove every wire name but the ports and those in keep (name -> bits)."""
    ports = set(mod["ports"])
    mod["netnames"] = {n: v for n, v in mod["netnames"].items() if n in ports}
    for n, bits in keep.items():
        mod["netnames"][n] = {"hide_name": 0, "bits": bits, "attributes": {"keep": "1"}}


def add_not(mod, a, y):
    mod["cells"][f"$equiv_not_{y}"] = {
        "hide_name": 1, "type": "$_NOT_", "parameters": {}, "attributes": {},
        "port_directions": {"A": "input", "Y": "output"}, "connections": {"A": [a], "Y": [y]}}


def new_bit(mod):
    mod.setdefault("_next", 1 + max(b for v in mod["netnames"].values() for b in v["bits"]
                                    if isinstance(b, int)))
    mod["_next"] += 1
    return mod["_next"] - 1


TB = r"""// Generated by rtl/equiv_match.py: the Verilog and the netlist side by side
// from reset, on the same random host traffic and pins. First every program
// word is written, so no latch is left at X; then random frames. Each tick
// prints the unpaired bits of both and the paired Verilog bits.
`timescale 1ns/1ps
module tb_equiv;
    reg clk = 0;
    always #5 clk = ~clk;
    reg        rst_n = 0, ena = 1;
    reg  [7:0] ui = 8'h04, uio_in = 0;
    wire [7:0] uo_g, uio_out_g, uio_oe_g, uo_t, uio_out_t, uio_oe_t;
    integer    seed = 1, i, j, k, f, n, ticks = 0, logging = 0;
    gold_top g (.ui_in(ui), .uo_out(uo_g), .uio_in(uio_in), .uio_out(uio_out_g),
                .uio_oe(uio_oe_g), .ena(ena), .clk(clk), .rst_n(rst_n));
    gate_top t (.ui_in(ui), .uo_out(uo_t), .uio_in(uio_in), .uio_out(uio_out_t),
                .uio_oe(uio_oe_t), .ena(ena), .clk(clk), .rst_n(rst_n));
    task tick;
        begin
            @(posedge clk); #1;
            ticks = ticks + 1;
            if ({$random(seed)} % 4 == 0) uio_in = $random(seed);
            ui[7:3] = $random(seed);
            if (logging) $fwrite(f, "%b %b %b\n", {UT}, {UG}, {PG});
        end
    endtask
    task hold(input integer n); begin repeat (n) tick; end endtask
    task send(input [7:0] b);
        integer q;
        begin
            for (q = 7; q >= 0; q = q - 1) begin
                ui[1] = b[q]; hold(4); ui[0] = 1; hold(4); ui[0] = 0;
            end
        end
    endtask
    task frame(input integer len, input [7:0] b0, input [7:0] b1, input [7:0] b2,
               input [7:0] b3, input [7:0] b4, input [7:0] b5);
        integer q;
        begin
            ui[2] = 0; hold(2);
            for (q = 0; q < len; q = q + 1)
                case (q)
                    0: send(b0); 1: send(b1); 2: send(b2); 3: send(b3); 4: send(b4); 5: send(b5);
                    default: send($random(seed));
                endcase
            hold(2); ui[2] = 1; hold(4);
        end
    endtask
    initial begin
        f = $fopen("sim.txt", "w");
        hold(4); rst_n = 1; hold(10);
        // Every word a mode write (mode is 9, its field in bits 27:23), every
        // third one lose_to (6), the rest any field, CRC widths 1 to 16. Both
        // harts then step through all 64 words for ever, so every setting
        // moves; the random frames below overwrite words as they go.
        for (i = 0; i < 64; i = i + 1) begin
            k = (i % 3 == 0) ? 6 : {$random(seed)} % 18;
            j = (k == 4) ? (1 + {$random(seed)} % 16) | ({$random(seed)} % 2) << 5 : $random(seed);
            frame(6, 8'h10, i, 8'h90 | (k >> 1), (k & 1) << 7, j[15:8], j[7:0]);
        end
        frame(2, 8'h30, 8'h03, 0, 0, 0, 0);
        logging = 1;
        for (n = 0; n < 1500; n = n + 1) begin
            k = {$random(seed)} % 10;
            j = {$random(seed)} % 2;
            case (k)
                0: frame(6, 8'h10, $random(seed), $random(seed), $random(seed), $random(seed), $random(seed));
                1, 2: frame(4, 8'h20 | j, {$random(seed)} % 12, $random(seed), $random(seed), 0, 0);
                3: frame(2, 8'h30, ({$random(seed)} % 4 == 0) ? 8'h00 : $random(seed), 0, 0, 0, 0);
                4: frame(3, 8'h40 | j, $random(seed), $random(seed), 0, 0, 0);
                5: frame(2 + {$random(seed)} % 6, 8'h50 | j, 0, 0, 0, 0, 0);
                6: frame(3, 8'h60 | j, 0, 0, 0, 0, 0);
                7: frame(7, 8'h70 | j, 0, 0, 0, 0, 0);
                8: frame(1 + {$random(seed)} % 6, $random(seed), $random(seed), $random(seed), $random(seed), $random(seed), $random(seed));
                default: hold({$random(seed)} % 200);
            endcase
            if ({$random(seed)} % 200 == 0) begin rst_n = 0; hold(3); rst_n = 1; hold(10); end
        end
        $fclose(f);
        $display("simulated %0d ticks", ticks);
        $finish;
    end
endmodule
"""


def write_tb(nt, ng, np_):
    tb = TB
    ut = ", ".join(f"t.u_t{i}" for i in range(nt)) or "1'b0"
    ug = ", ".join(f"g.u_g{i}" for i in range(ng)) or "1'b0"
    pg = ", ".join(f"g.p_g{i}" for i in range(np_)) or "1'b0"
    tb = tb.replace("{UT}", "{" + ut + "}").replace("{UG}", "{" + ug + "}").replace("{PG}", "{" + pg + "}")
    with open("tb_equiv.v", "w") as f:
        f.write(tb)


def classify(gold, gstate, pairs, left_gold):
    """Sort the unpaired Verilog bits. A twin has the same D, clock, reset,
    enable and reset value as a paired register, so the two are equal on
    every tick: synthesis merged them. A constant has a constant D, the same
    as its reset value: synthesis removed it. The rest go to the simulation."""
    key = {}
    cells = {v[0] for v in gstate.values()}
    for cname, c in gold["cells"].items():
        con = c["connections"]
        if cname not in cells:
            continue
        for k, q in enumerate(con["Q"]):
            if isinstance(q, int):
                dd = con["D"][k] if "D" in con else None
                key[q] = (str(dd), str(con.get("CLK", ["-"])[0]), str(con.get("ARST", ["-"])[0]),
                          str(con.get("EN", ["-"])[0]), gstate[q][2], c["type"],
                          json.dumps(c.get("parameters", {}).get("CLK_POLARITY")),
                          json.dumps(c.get("parameters", {}).get("ARST_POLARITY")),
                          json.dumps(c.get("parameters", {}).get("EN_POLARITY")))
    by_key = {}
    for gb in set(pairs.values()):
        by_key.setdefault(key.get(gb), gb)
    twins, consts, rest = {}, {}, []
    for gb in left_gold:
        k = key.get(gb)
        if k is not None and k in by_key:
            twins[gb] = by_key[k]
        elif k is not None and k[0] in ("0", "1") and gstate[gb][2] in (None, k[0]):
            consts[gb] = k[0]
        else:
            rest.append(gb)
    return twins, consts, rest


def cmd_names(gold_path, gate_path):
    gd, td = load(gold_path), load(gate_path)
    gold, gate = gd["modules"][TOP], td["modules"][TOP]
    pairs, left_gate, left_gold, gstate, tstate = name_pairs(gold, gate)
    twins, consts, rest = classify(gold, gstate, pairs, left_gold)
    for i, tb in enumerate(left_gate):
        gate["netnames"][f"u_t{i}"] = {"hide_name": 0, "bits": [tb], "attributes": {"keep": "1"}}
    for i, gb in enumerate(rest):
        gold["netnames"][f"u_g{i}"] = {"hide_name": 0, "bits": [gb], "attributes": {"keep": "1"}}
    save("sim_gold.json", gd)
    save("sim_gate.json", td)
    with open("sim_names.txt", "w") as f:
        f.write(" ".join(f"u_t{i}" for i in range(len(left_gate))) + "\n")
        f.write(" ".join(f"u_g{i}" for i in range(len(rest))) + "\n\n")
    write_tb(len(left_gate), len(rest), 0)
    print(f"state: netlist {len(tstate)}, Verilog {len(gstate)}; paired by name {len(pairs)}; "
          f"Verilog bits merged by synthesis {len(twins)}, constant {len(consts)}; "
          f"left {len(left_gate)} in the netlist, {len(rest)} in the Verilog")


def cmd_pair(gold_path, gate_path, sim_path):
    gd, td = load(gold_path), load(gate_path)
    gold, gate = gd["modules"][TOP], td["modules"][TOP]
    pairs, left_gate, left_gold, gstate, tstate = name_pairs(gold, gate)
    twins, consts, rest = classify(gold, gstate, pairs, left_gold)
    # sim.txt: one line per tick, three bit strings: u_t*, u_g* and an unused 0.
    with open("sim_names.txt") as f:
        groups = [l.split() for l in f.read().splitlines()]
    cols = [[] for _ in groups]
    with open(sim_path) as f:
        for line in f:
            parts = line.split()
            if len(parts) != 3:
                continue
            for g, s in enumerate(parts):
                cols[g].append(s)
    sig = {}
    for g, names in enumerate(groups):
        rows = cols[g]
        for k, nm in enumerate(names):
            # %b prints the concatenation's first name leftmost.
            sig[nm] = "".join(r[k] for r in rows)
    inv = {n: s.translate(str.maketrans("01", "10")) for n, s in sig.items()}
    gnames = bit_names(gold)
    problems, notes = [], []
    gold_extra = {}        # Verilog bit -> ("bit", netlist bit) or ("const", value)
    gate_pair = {}         # netlist bit -> (Verilog bit, inverted)
    for tb, gb in pairs.items():
        gate_pair[tb] = (gb, False)
    # Pairs given in hints.txt, one per line: netlist bit, Verilog bit name, 1 if inverted.
    # For bits the simulation never moved: the proof shows whether a hint is right.
    by_name = {n: b for b, ns in gnames.items() for n in ns}
    hinted = set()
    try:
        with open("hints.txt") as f:
            for line in f:
                if line.strip() and not line.startswith("#"):
                    tb, nm, x = line.split()
                    gate_pair[int(tb)] = (by_name[nm], x == "1")
                    hinted.add(int(tb))
                    notes.append(f"netlist bit {tb} = {'NOT ' if x == '1' else ''}{nm} (hint)")
    except FileNotFoundError:
        pass
    hinted_gold = {gate_pair[t][0] for t in hinted}
    # Unnamed netlist bits: the unpaired Verilog bit they always equal, or always differ from.
    unsure = []
    for i, tb in enumerate(left_gate):
        if tb in hinted:
            continue
        s = sig[f"u_t{i}"]
        cands = [(j, False) for j in range(len(rest)) if sig[f"u_g{j}"] == s] + \
                [(j, True) for j in range(len(rest)) if inv[f"u_g{j}"] == s]
        # Kept inverted means opposite reset values; kept as is, the same.
        cands = [(j, x) for j, x in cands if (gstate[rest[j]][2] != tstate[tb][2]) == x
                 and rest[j] not in hinted_gold]
        if len(cands) != 1 or len(set(s)) < 2:
            unsure.append(tb)
            continue
        j, x = cands[0]
        gate_pair[tb] = (rest[j], x)
        notes.append(f"netlist bit {tb} = {'NOT ' if x else ''}{gnames.get(rest[j], ['?'])[0]} (by value)")
    # The rest by what their next value depends on: the paired state bits and
    # ports in the fan-in of D, the same set on both sides for a true pair.
    if unsure:
        taken = {gb for gb, _ in gate_pair.values()}
        g2s = {gb: tb for tb, (gb, _) in gate_pair.items()}
        for gb, twin in twins.items():
            if twin in g2s:
                g2s[gb] = g2s[twin]
        free_gold = [gb for gb in rest if gb not in taken and gb not in hinted_gold]
        tsup = {tb: support(gate, tb, tstate, lambda b: ("s", b) if b in gate_pair else None) for tb in unsure}
        gsup = {gb: support(gold, gb, gstate, lambda b: ("s", g2s[b]) if b in g2s else None) for gb in free_gold}
        for tb in unsure:
            scored = []
            for gb in free_gold:
                x = gstate[gb][2] != tstate[tb][2]
                a, b = tsup[tb], gsup[gb]
                j = len(a & b) / max(1, len(a | b))
                scored.append((j, gb, x))
            scored.sort(reverse=True)
            if scored and scored[0][0] >= 0.9 and (len(scored) == 1 or scored[1][0] < scored[0][0]):
                j, gb, x = scored[0]
                gate_pair[tb] = (gb, x)
                free_gold.remove(gb)
                notes.append(f"netlist bit {tb} = {'NOT ' if x else ''}{gnames.get(gb, ['?'])[0]}"
                             f" (by fan-in, {j:.2f} against {scored[1][0] if len(scored) > 1 else 0:.2f})")
            else:
                top = ", ".join(f"{gnames.get(g, ['?'])[0]} {j:.2f}" for j, g, _ in scored[:3])
                problems.append(f"netlist bit {tb} ({len(tsup[tb])} inputs): no clear partner ({top}); left free")
    taken = {gb for gb, _ in gate_pair.values()}
    rev = {gb: tb for tb, (gb, x) in gate_pair.items() if not x}
    for gb, twin in twins.items():
        gold_extra[gb] = ("bit", rev[twin])
    for gb, v in consts.items():
        gold_extra[gb] = ("const", v)
    # The rest stay free: if one mattered, the proof would fail, not pass.
    free = [gb for gb in rest if gb not in taken]
    # Shared names: s<n> on both sides.
    keep_g, keep_t, n = {}, {}, 0
    for tb, (gb, x) in sorted(gate_pair.items()):
        if x:
            # A flip-flop kept inverted becomes the same circuit storing the
            # true value: D inverted, the opposite reset value, and an inverter
            # after it for its readers. The pair's name goes on the new output,
            # so the logic reading it is cut there like every other pair.
            c = gate["cells"][tstate[tb][0]]
            if not re.match(r"\$_DFF_[PN][PN][01]_$", c["type"]):
                problems.append(f"netlist bit {tb}: kept inverted in a {c['type']}; left free")
                continue
            d_old = c["connections"]["D"][0]
            d_new, q_new = new_bit(gate), new_bit(gate)
            add_not(gate, d_old, d_new)
            c["connections"]["D"] = [d_new]
            c["connections"]["Q"] = [q_new]
            c["type"] = c["type"][:-2] + ("1" if c["type"][-2] == "0" else "0") + "_"
            add_not(gate, q_new, tb)
            keep_t[f"s{n}"] = [q_new]
        else:
            keep_t[f"s{n}"] = [tb]
        keep_g[f"s{n}"] = [gb]
        n += 1
    # Merge as synthesis did: whatever reads a twin reads its partner instead,
    # and whatever reads a constant register reads the constant. A twin has
    # the partner's D, clock, reset and reset value, so the two hold the same
    # value after any reset; a constant holds its value after any reset. Two
    # names for one netlist bit would let the proof treat them as different.
    rep = {gb: twin for gb, twin in twins.items()}
    rep.update({gb: v for gb, v in consts.items()})
    for c in gold["cells"].values():
        dirs = c.get("port_directions", {})
        for p, bits in c["connections"].items():
            if dirs.get(p) == "input":
                c["connections"][p] = [rep.get(b, b) if isinstance(b, int) else b for b in bits]
    for p in gold["ports"].values():
        if p["direction"] == "output":
            p["bits"] = [rep.get(b, b) if isinstance(b, int) else b for b in p["bits"]]
    for m in (gold, gate):
        for k in ("_next", "_drv", "_port"):
            m.pop(k, None)
    with open("pairs.txt", "w") as f:            # s<n> -> the Verilog register bit
        for nm, bits in keep_g.items():
            f.write(f"{nm} {gnames.get(bits[0], ['?'])[0]}\n")
    strip_names(gold, keep_g)
    strip_names(gate, keep_t)
    save("gold_c.json", gd)
    save("gate_c.json", td)
    kinds = {}
    for how in gold_extra.values():
        kinds[how[0]] = kinds.get(how[0], 0) + 1
    print(f"pairs {n}: {len(pairs)} by name, {len(gate_pair) - len(pairs)} by value"
          f" ({sum(1 for _, x in gate_pair.values() if x)} inverted),"
          f" {kinds.get('bit', 0)} merged twins, {kinds.get('const', 0)} constants;"
          f" {len(free)} Verilog bits left free")
    for s in notes:
        print("   ", s)
    for p in problems:
        print("   ", p)
    sys.exit(0)


if __name__ == "__main__":
    if sys.argv[1] == "names":
        cmd_names(sys.argv[2], sys.argv[3])
    else:
        cmd_pair(sys.argv[2], sys.argv[3], sys.argv[4])
