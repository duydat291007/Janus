"""Plant every simple bug in the hart and count which replay catches it.

mutate_rtl.sh plants 42 bugs chosen by hand. This plants them mechanically:
at every site in the hart's logic (its functions, tasks and always blocks)
one change at a time: == and != swapped, && and || swapped, a 1'b0 and 1'b1
swapped, + and - swapped, < and > swapped, ^ made |, a ! or ~ dropped, and
a plain assignment deleted. Each bug is replayed against the test vectors
(run.sh) and against random programs (fuzz_run.sh), stopping at the first
hart that differs, so the report says which of the two catches it.
A bug that hangs the bench (a tick that never ends) counts as caught.
Every hart is replayed twice, the second time after a restart (+twice), so a
bug in what the hart clears when the host stops it can be caught too.

Run in WSL from rtl/, after run.sh and fuzz_run.sh have recorded vectors:
    python3 mutate_auto.py [fuzz vector dir]   (MUT_EVERY=n keeps every nth bug)
"""
import concurrent.futures
import glob
import os
import re
import subprocess
import sys

HOME = os.path.expanduser("~")
BUILD = os.path.join(HOME, "janus-tools", "build")
OUT = os.path.join(BUILD, "mut_auto")
TESTS = os.path.join(BUILD, "vec")
FUZZ = sys.argv[1] if len(sys.argv) > 1 else os.path.join(BUILD, "fuzz", "vec")
EVERY = int(os.environ.get("MUT_EVERY", "1"))
TOOLS = os.path.join(HOME, "oss-cad-suite", "bin")
os.environ["PATH"] = TOOLS + os.pathsep + os.environ["PATH"]

# (name, pattern, replacement). Patterns see only the code part of a line.
OPERATORS = [
    ("== to !=", r"==", "!="),
    ("!= to ==", r"!=", "=="),
    ("&& to ||", r"&&", "||"),
    ("|| to &&", r"\|\|", "&&"),
    ("1'b1 to 1'b0", r"1'b1", "1'b0"),
    ("1'b0 to 1'b1", r"1'b0", "1'b1"),
    ("+ to -", r"(?<=\s)\+(?=\s)", "-"),
    ("- to +", r"(?<=\s)-(?=\s)", "+"),
    ("< to >", r"(?<=\s)<(?=\s)", ">"),
    ("> to <", r"(?<=\s)>(?=\s)", "<"),
    ("^ to |", r"(?<=\s)\^(?=\s)", "|"),
    ("! dropped", r"!(?!=)", ""),
    ("~ dropped", r"~", ""),
]
ASSIGN = re.compile(r"^(\s*)[A-Za-z_][\w\[\]:.' +-]*\s=\s[^=].*;\s*$")


def code_part(line):
    return line.split("//", 1)[0]


def mutants(lines):
    """Yield (line number, description, mutated line) for the hart's logic."""
    start = next(i for i, l in enumerate(lines) if l.startswith("    function automatic is_mine"))
    for n in range(start, len(lines)):
        line = lines[n]
        code = code_part(line)
        rest = line[len(code):]
        if not code.strip() or "dbg" in code or code.strip().startswith("`"):
            continue
        for name, pat, rep in OPERATORS:
            for m in re.finditer(pat, code):
                yield n, name, code[:m.start()] + rep + code[m.end():] + rest
        if ASSIGN.match(code) and not re.match(r"\s*(if|else|for|end|begin)\b", code):
            yield n, "assignment deleted", ASSIGN.match(code).group(1) + ";" + rest


def differs(vvp, base):
    try:
        r = subprocess.run(["vvp", vvp, f"+base={base}", "+twice"], capture_output=True, text=True,
                           timeout=60)
    except subprocess.TimeoutExpired:
        return True
    return "OK " not in r.stdout


def caught(pool, vvp, bases, batch):
    for i in range(0, len(bases), batch):
        if any(pool.map(lambda b: differs(vvp, b), bases[i:i + batch])):
            return True
    return False


def main():
    src = open("janus_hart.v").read().split("\n")
    os.makedirs(OUT, exist_ok=True)
    tests = sorted(m[:-5] for m in glob.glob(os.path.join(TESTS, "*.meta")))
    fuzz = sorted(m[:-5] for m in glob.glob(os.path.join(FUZZ, "*.meta")))
    assert tests and fuzz, "record the vectors first (run.sh, fuzz_run.sh)"
    all_mutants = list(mutants(src))[::EVERY]
    workers = os.cpu_count() or 4
    counts = dict(total=0, compiled=0, tests=0, fuzz=0, either=0)
    report = open(os.path.join(OUT, "results.txt"), "w")
    with concurrent.futures.ThreadPoolExecutor(workers) as pool:
        # Every hart must replay on the hart as it is, or a bug would look
        # caught by a hart that fails anyway.
        vvp = os.path.join(OUT, "base.vvp")
        subprocess.run(["iverilog", "-g2012", "-o", vvp, "tb_replay.v", "janus_hart.v"],
                       check=True)
        failing = [b for b, bad in zip(tests + fuzz,
                                       pool.map(lambda b: differs(vvp, b), tests + fuzz)) if bad]
        if failing:
            sys.exit(f"{len(failing)} harts fail on the hart as it is, first {failing[0]}")
        print(f"baseline: {len(tests)} test harts and {len(fuzz)} random ones replay", flush=True)
        for k, (n, name, new) in enumerate(all_mutants):
            counts["total"] += 1
            path, vvp = os.path.join(OUT, "mut.v"), os.path.join(OUT, "mut.vvp")
            open(path, "w").write("\n".join(src[:n] + [new] + src[n + 1:]))
            r = subprocess.run(["iverilog", "-g2012", "-o", vvp, "tb_replay.v", path],
                               capture_output=True)
            if r.returncode:
                line = f"NO COMPILE   {n + 1}: {name}"
            else:
                counts["compiled"] += 1
                by_tests = caught(pool, vvp, tests, workers * 4)
                by_fuzz = caught(pool, vvp, fuzz, workers * 4)
                counts["tests"] += by_tests
                counts["fuzz"] += by_fuzz
                counts["either"] += by_tests or by_fuzz
                tag = {(True, True): "BOTH", (True, False): "TESTS ONLY",
                       (False, True): "FUZZ ONLY", (False, False): "SURVIVED"}[by_tests, by_fuzz]
                line = f"{tag:<12} {n + 1}: {name}: {new.strip()[:90]}"
            print(line, file=report, flush=True)
            if not line.startswith(("BOTH", "NO COMPILE")):
                print(line, flush=True)
            if k % 50 == 49:
                print(f"... {k + 1} of {len(all_mutants)}", flush=True)
    c = counts
    print(f"bugs {c['total']}, compiled {c['compiled']}: caught by the tests {c['tests']}, "
          f"by the random programs {c['fuzz']}, by either {c['either']}, "
          f"by neither {c['compiled'] - c['either']}")


if __name__ == "__main__":
    main()
