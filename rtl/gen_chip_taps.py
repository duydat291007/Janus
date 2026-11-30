"""Write the chip proof's copy of the chip's top level: src/janus_chip.v with
output ports added that carry internal signals out, and no logic changed.

The free Yosys frontend has no hierarchical references, so the proof
(chip_ind.sv) cannot look inside the chip by name. Each edit below is a
plain insertion at an anchor that must appear exactly once; if the source
changes so that one does not, this stops.

Writes <out>/janus_chip_taps.v and <out>/chip_taps.vh (the offsets into tap0,
tap1 and tap_top).
Run from the project root: python3 rtl/gen_chip_taps.py <out folder> [source]
"""
import os
import sys

# What each hart stand-in (rtl/hart_free.v) echoes back on tap_in: its inputs.
HART_IN = [("rst", 1), ("wire_in", 8), ("od_mask", 8), ("base_role", 2), ("reset_pc", 6),
           ("addr_reg", 8), ("ins", 32), ("tx_valid", 1), ("tx_ctl", 2), ("tx_data", 8),
           ("cfg_we", 1), ("cfg_addr", 3), ("cfg_data", 16)]
# What each janus_unit adds: its registers and the signals around its queues.
UNIT = [("role", 2), ("addr", 8), ("od_mask", 8), ("rot", 3), ("start", 6), ("overflow", 1),
        ("pending", 8), ("pending_valid", 1), ("tx_empty", 1), ("tx_full", 1), ("rx_full", 1),
        ("rx_in", 1), ("rx_din", 8), ("oe", 8), ("ov", 8), ("tx_pop", 1), ("tx_clear", 1),
        ("rx_push", 1), ("seen_push", 1), ("seen_push2", 1), ("push_data", 8), ("push_data2", 8),
        ("violations", 8), ("pc", 6), ("state", 4), ("cur_role", 2), ("arb_lost", 1), ("rx_empty", 1),
        ("tx_wp", 5), ("tx_rp", 5), ("rx_wp", 5), ("rx_rp", 5), ("tx_mem", 160), ("rx_mem", 128)]
# What the top level adds: the host port's registers and the program write pulse.
TOP = [("sck_s", 3), ("cs_s", 3), ("mosi_s", 2), ("shift", 8), ("miso_sr", 8), ("cmd", 8),
       ("bits", 3), ("index", 3), ("miso", 1), ("reload", 1), ("a0", 8), ("b0", 8), ("b1", 8),
       ("b2", 8), ("snap", 38), ("we_d", 1), ("wpulse", 1), ("rd_full", 1)]
HART_W = sum(w for _, w in HART_IN)
UNIT_W = HART_W + sum(w for _, w in UNIT)
TOP_W = sum(w for _, w in TOP)


def concat(fields, prefix=""):
    """Highest field first, so the first listed has the lowest offset."""
    return "{" + ", ".join(prefix + n for n, _ in reversed(fields)) + "}"


def offsets(fields, base, tag):
    out, at = [], base
    for name, width in fields:
        out.append(f"localparam T_{tag}{name.upper()} = {at};   // {width} bit{'s' if width > 1 else ''}")
        at += width
    return out


def is_subsequence(short, long):
    it = iter(long)
    return all(c in it for c in short)


def insert_once(text, anchor, new):
    if text.count(anchor) != 1:
        sys.exit(f"gen_chip_taps.py: anchor found {text.count(anchor)} times: {anchor[:60]!r}")
    # Only ever add text: every character of the anchor stays, in order.
    assert is_subsequence(anchor, new), anchor
    return text.replace(anchor, new)


def main(out, src=os.path.join("src", "janus_chip.v")):
    with open(src, encoding="utf-8") as f:
        t = f.read()
    # The queue's pointers and its memory, flattened with entry 0 lowest.
    t = insert_once(t, "module janus_fifo #(parameter W = 8, parameter LOG = 3) (\n",
                    "module janus_fifo #(parameter W = 8, parameter LOG = 3) (\n"
                    "    output [LOG:0]  t_wp, t_rp,\n    output [W * (1 << LOG) - 1:0] t_mem,\n")
    e = t.index("endmodule")
    t = (t[:e] + "    assign t_wp = wp;\n    assign t_rp = rp;\n    genvar ti;\n"
         "    generate for (ti = 0; ti < (1 << LOG); ti = ti + 1) begin : tap_mem\n"
         "        assign t_mem[W * ti +: W] = mem[ti];\n    end endgenerate\n" + t[e:])
    t = insert_once(t, "tx_fifo (\n        .clk(clk),",
                    "tx_fifo (\n        .t_wp(tx_wp), .t_rp(tx_rp), .t_mem(tx_mem), .clk(clk),")
    t = insert_once(t, "rx_fifo (\n        .clk(clk),",
                    "rx_fifo (\n        .t_wp(rx_wp), .t_rp(rx_rp), .t_mem(rx_mem), .clk(clk),")
    t = insert_once(t, "module janus_unit (\n    input         clk,",
                    f"module janus_unit (\n    output [{UNIT_W - 1}:0] tap,\n    input         clk,")
    t = insert_once(t, ".cfg_data(reg_data));", ".cfg_data(reg_data), .tap_in(hart_tap));")
    t = insert_once(t, "    janus_hart hart (\n",
                    f"    wire [{HART_W - 1}:0] hart_tap;\n    wire [4:0] tx_wp, tx_rp, rx_wp, rx_rp;\n"
                    "    wire [159:0] tx_mem;\n    wire [127:0] rx_mem;\n    janus_hart hart (\n")
    u = t.index("module janus_unit (")
    e = t.index("endmodule", u)
    t = t[:e] + f"    assign tap = {{{concat(UNIT)[1:-1]}, hart_tap}};\n" + t[e:]
    t = insert_once(t, "module tt_um_duydat291007_janus (\n",
                    f"module tt_um_duydat291007_janus (\n    output [{UNIT_W - 1}:0] tap0, tap1,\n"
                    f"    output [2047:0] tap_words,\n    output [2:0] tap_run,\n    output [{TOP_W - 1}:0] tap_top,\n")
    t = insert_once(t, "janus_unit u0 (.clk(clk),", "janus_unit u0 (.tap(tap0), .clk(clk),")
    t = insert_once(t, "janus_unit u1 (.clk(clk),", "janus_unit u1 (.tap(tap1), .clk(clk),")
    t = insert_once(t, "    wire unused = &{ena, ui_in[7:3], 1'b0};\nendmodule",
                    "    wire unused = &{ena, ui_in[7:3], 1'b0};\n"
                    "    assign tap_words = words;\n    assign tap_run = {loopback, run1, run0};\n"
                    f"    assign tap_top = {concat(TOP)};\nendmodule")
    with open(src, encoding="utf-8") as f:
        assert is_subsequence(f.read(), t), "an edit removed source text"
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "janus_chip_taps.v"), "w", encoding="utf-8", newline="\n") as f:
        f.write("// Generated by rtl/gen_chip_taps.py from src/janus_chip.v. Do not edit.\n" + t)
    lines = ["// Generated by rtl/gen_chip_taps.py. Offsets into tap0 and tap1 (T_H_, T_U_) and tap_top (T_T_).",
             f"localparam T_HART_W = {HART_W};", f"localparam T_UNIT_W = {UNIT_W};",
             f"localparam T_TOP_W = {TOP_W};"]
    lines += offsets(HART_IN, 0, "H_") + offsets(UNIT, HART_W, "U_") + offsets(TOP, 0, "T_")
    with open(os.path.join(out, "chip_taps.vh"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print(f"taps: hart {HART_W} bits, unit {UNIT_W} bits")


if __name__ == "__main__":
    main(*sys.argv[1:3]) if len(sys.argv) > 1 else main(os.path.join("rtl", "build"))
