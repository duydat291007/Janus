"""Plant one bug in the paired netlist, for rtl/mutate_equiv.sh.
Usage, in a copy of the equivalence folder:
  python3 equiv_mutate.py d REGISTER      change the logic gate feeding REGISTER's D
  python3 equiv_mutate.py port PORT[i]    change the logic gate driving an output pin
  python3 equiv_mutate.py reset REGISTER  give REGISTER's flip-flop the other reset value
  python3 equiv_mutate.py en REGISTER     change the logic gate feeding a latch's enable
REGISTER is a Verilog name from pairs.txt, such as cmd[4]. It rewrites
gate_c.json and prints the cell it changed.
"""
import json
import sys

TOP = "tt_um_duydat291007_janus"
DUAL = {"$_AND_": "$_OR_", "$_OR_": "$_AND_", "$_NAND_": "$_NOR_", "$_NOR_": "$_NAND_",
        "$_XOR_": "$_XNOR_", "$_XNOR_": "$_XOR_", "$_ANDNOT_": "$_ORNOT_", "$_ORNOT_": "$_ANDNOT_",
        "$_AOI3_": "$_OAI3_", "$_OAI3_": "$_AOI3_", "$_AOI4_": "$_OAI4_", "$_OAI4_": "$_AOI4_",
        "$_NOT_": "$_BUF_", "$_BUF_": "$_NOT_"}


def main(kind, target):
    with open("gate_c.json") as f:
        j = json.load(f)
    m = j["modules"][TOP]
    drv = {}
    for name, c in m["cells"].items():
        for p, bits in c["connections"].items():
            if c.get("port_directions", {}).get(p) == "output":
                for b in bits:
                    drv[b] = name
    with open("pairs.txt") as f:
        s = {v: k for k, v in (line.split() for line in f)}
    if kind == "port":
        pname, i = target.rstrip("]").split("[")
        bit = m["ports"][pname]["bits"][int(i)]
    else:
        q = m["netnames"][s[target]]["bits"][0]
        flop = m["cells"][drv[q]]
        if kind == "reset":
            t = flop["type"]
            flop["type"] = t[:-2] + ("1" if t[-2] == "0" else "0") + "_"
            print(f"{drv[q]}: {t} -> {flop['type']}")
            json.dump(j, open("gate_c.json", "w"))
            return
        bit = flop["connections"]["E" if kind == "en" else "D"][0]
    # The nearest gate on the way back from that bit that has a dual, through
    # logic only: not through a flip-flop or latch.
    todo, seen = [bit], set()
    while todo:
        b = todo.pop(0)
        if b in seen or b not in drv:
            continue
        seen.add(b)
        c = m["cells"][drv[b]]
        t = c["type"]
        if "DFF" in t or "DLATCH" in t:
            continue
        if t == "$_MUX_":
            c["connections"]["A"], c["connections"]["B"] = c["connections"]["B"], c["connections"]["A"]
            print(f"{drv[b]}: $_MUX_ inputs swapped")
            break
        if t in DUAL and t not in ("$_NOT_", "$_BUF_"):
            c["type"] = DUAL[t]
            print(f"{drv[b]}: {t} -> {DUAL[t]}")
            break
        todo += [x for p, bs in c["connections"].items()
                 if c.get("port_directions", {}).get(p) == "input" for x in bs if isinstance(x, int)]
    else:
        sys.exit("no gate with a dual found")
    with open("gate_c.json", "w") as f:
        json.dump(j, f)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
