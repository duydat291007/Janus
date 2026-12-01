"""Write the two copies of the hart that prescale_ind.sv compares.

  janus_hart.v        -> OUT/janus_hart_st.v      the hart, with one more
                                                  FORMAL port, dbg_st: every
                                                  register it has, but a few
  janus_hart.v        -> OUT/janus_hart_gated.v   the same, renamed
                                                  janus_hart_gated, with a
                                                  clock enable `en` on its
                                                  main always block and its
                                                  prescaler turned off

dbg_st leaves out only the prescaler's own counter (div_cnt), the integer
loop index, the working variables set within a tick before they are read
(TEMPS), and the five pulses (tx_pop, tx_clear, rx_push, seen_push,
seen_push2 and their _r working copies), which the hart clears on every
clock, ticked or not; prescale_ind.sv compares those apart.

Every edit is an insertion: the script stops unless the original text
survives, in order, in each copy. It also stops unless the prescaler setting
c_div is read in the hart only where it is expected: the prescaler line
itself and the FORMAL debug outputs. So the gated copy, whose prescaler line
is turned off, is a hart that has no prescaler.

Run from the project root: python3 rtl/gen_hart_prescale.py OUT
"""
import os
import re
import sys

SRC = os.path.join("rtl", "janus_hart.v")
SKIP = {"div_cnt", "j", "tx_pop", "tx_clear", "rx_push", "seen_push", "seen_push2",
        "tx_pop_r", "tx_clear_r", "rx_push_r", "seen_push_r", "seen_push2_r"}
# Working variables, set within a tick before they are read, with no reset
# value: not state. (src_eff, declared beside them, carries from one tick
# to the next and is compared.) Leaving them out cannot hide a difference:
# one read before it is set would carry into the compared state or outputs.
TEMPS = {"fired", "taken", "is_data", "src_const", "fb", "level", "lvl", "raw", "broke",
         "coded", "fire_to", "diff", "tw", "masked"}


def is_subsequence(small, big):
    it = iter(big)
    return all(ch in it for ch in small)


def insert(text, anchor, new):
    """Replace the one occurrence of anchor with new, which must contain it
    as a subsequence: only insertions."""
    assert text.count(anchor) == 1, f"anchor not found exactly once: {anchor!r}"
    assert is_subsequence(anchor, new), f"not an insertion: {anchor!r} -> {new!r}"
    return text.replace(anchor, new)


def registers(text):
    """(name, width) of every reg the module declares, ports included, in order."""
    body = text[:text.index("    assign state = s;")]
    out = []
    for m in re.finditer(r"(?:output\s+)?reg\s*(\[(\d+):0\])?\s*([^;\n]+?)\s*(?:;|,\s*(?://.*)?$)",
                         body, re.M):
        width = int(m.group(2)) + 1 if m.group(2) else 1
        for name in m.group(3).split(","):
            name = name.split("//")[0].strip()
            if re.fullmatch(r"[A-Za-z_]\w*", name):
                out.append((name, width))
    return out


def main(out_dir):
    with open(SRC, encoding="utf-8") as f:
        src = f.read()
    # c_div is read only by the prescaler and the FORMAL debug outputs.
    reads = [ln.strip() for ln in src.splitlines()
             if re.search(r"\bc_div\b", ln) and not re.search(r"\bc_div\s*=[^=]", ln)
             and not re.match(r"\s*reg\b", ln)]
    assert reads == ["assign dbg_cset = {c_rs_en, c_rs_pin, c_lose, c_err, c_div, div_cnt, c_brk_en, c_brk,",
                     "&& !c_l2_en && c_div == 0 && div_cnt == 0",
                     "end else if (div_cnt != c_div) begin"], reads
    declared = [n for n, _ in registers(src)]
    assert TEMPS <= set(declared), TEMPS - set(declared)
    regs = [(n, w) for n, w in registers(src) if n not in SKIP | TEMPS]
    names = [n for n, _ in regs]
    assert len(names) == len(set(names)), "a register listed twice"
    for must in ("oe", "pc_sel", "s", "crc", "f_cnt", "cfg6", "c_div", "src_eff", "tx", "held1"):
        assert must in names, must
    width = sum(w for _, w in regs)
    port = f"    output            dbg_clean,\n    output     [{width - 1}:0] dbg_st\n`endif\n);"
    st = insert(src, "    output            dbg_clean\n`endif\n);", port)
    st = insert(st, "    assign state = s;\n",
                "    assign state = s;\n`ifdef FORMAL\n    assign dbg_st = {" + ", ".join(names) + "};\n`endif\n")
    gated = insert(st, "module janus_hart (", "module janus_hart_gated (")
    gated = insert(gated, f"    output     [{width - 1}:0] dbg_st\n`endif\n);",
                   f"    output     [{width - 1}:0] dbg_st,\n    input             en\n`endif\n);")
    gated = insert(gated, "      end else begin\n        tx_pop_r = 1'b0;",
                   "      end else if (en) begin\n        tx_pop_r = 1'b0;")
    gated = insert(gated, "        end else if (div_cnt != c_div) begin",
                   "        end else if (1'b0 && div_cnt != c_div) begin")
    for text in (st, gated):
        assert is_subsequence(src, text), "an edit removed something"
    os.makedirs(out_dir, exist_ok=True)
    for name, text in (("janus_hart_st.v", st), ("janus_hart_gated.v", gated)):
        with open(os.path.join(out_dir, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    with open(os.path.join(out_dir, "hart_st.vh"), "w", encoding="utf-8", newline="\n") as f:
        f.write(f"// Generated by rtl/gen_hart_prescale.py. Do not edit.\nlocalparam ST_W = {width};\n")
    print(f"dbg_st: {len(regs)} registers, {width} bits; left out: {', '.join(sorted(SKIP))}")


if __name__ == "__main__":
    main(sys.argv[1])
