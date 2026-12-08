#!/usr/bin/env python3
"""Render a cycle-aligned logic-analyzer table from a VCD file.

Usage: vcd_ascii.py <file.vcd> <start_cycle> <end_cycle> [sig,sig,...]

Samples every selected signal just before each negedge of clk, i.e. the
stable value during the cycle that started at posedge N. Cycle 0 is the
first posedge of clk seen in the VCD.
"""
import sys


def parse_vcd(path):
    ids = {}          # vcd id -> (name, width)
    changes = {}      # vcd id -> list of (time, value-str)
    time = 0
    with open(path, "r") as f:
        for line in f:
            line = line.strip()
            if line.startswith("$var"):
                parts = line.split()
                # $var <type> <width> <id> <name> $end
                width = int(parts[2])
                ident = parts[3]
                name = parts[4]
                ids[ident] = (name, width)
                changes[ident] = []
            elif line.startswith("#"):
                time = int(line[1:])
            elif line and line[0] in "01xz" and len(line) > 1:
                ident = line[1:]
                if ident in changes:
                    changes[ident].append((time, line[0]))
            elif line and line[0] == "b":
                val, ident = line[1:].split()
                if ident in changes:
                    changes[ident].append((time, val))
    return ids, changes


def value_at(series, t):
    """Last value at or before time t (series sorted by time)."""
    lo, hi = 0, len(series)
    while lo < hi:
        mid = (lo + hi) // 2
        if series[mid][0] <= t:
            lo = mid + 1
        else:
            hi = mid
    return series[lo - 1][1] if lo > 0 else "x"


def main():
    path, c0, c1 = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    want = sys.argv[4].split(",") if len(sys.argv) > 4 else None

    ids, changes = parse_vcd(path)

    # locate clk and its edges
    clk_id = None
    for ident, (name, width) in ids.items():
        if name == "clk" and width == 1:
            clk_id = ident
    if clk_id is None:
        sys.exit("no clk found")
    edges = [t for t, v in changes[clk_id]]
    pos = [t for t, v in changes[clk_id] if v == "1"]
    neg = [t for t, v in changes[clk_id] if v == "0"]
    if not pos or not neg:
        sys.exit("no clk edges")
    # sample point for cycle N: just before the negedge that follows posedge N
    samples = []
    pi = 0
    for nt in neg:
        while pi < len(pos) and pos[pi] < nt:
            pi += 1
        if pi > 0:
            samples.append(nt - 1)  # stable value of cycle pos[pi-1]
    if c1 >= len(samples):
        c1 = len(samples) - 1

    # select signals (dedupe by name: tb and dut ports appear twice)
    sigs = []
    seen = set()
    for ident, (name, width) in ids.items():
        if name in ("clk",) or name in seen:
            continue
        if want and name not in want:
            continue
        seen.add(name)
        sigs.append((name, width, ident))
    order = {n: i for i, n in enumerate(want)} if want else {}
    sigs.sort(key=lambda s: order.get(s[0], 99))

    # column widths
    def fmt(v, width):
        if "x" in v or "z" in v:
            return "x" * max(1, (width + 3) // 4)
        n = int(v, 2)
        return ("%%0%dx" % max(1, (width + 3) // 4)) % n

    hdr = " cyc |" + "|".join(" %-*s" % (max(4, (w + 3) // 4), n) for n, w, _ in sigs)
    print(hdr)
    print("-" * len(hdr))
    for c in range(c0, c1 + 1):
        t = samples[c]
        row = "%4d |" % c
        for name, width, ident in sigs:
            v = value_at(changes[ident], t)
            row += " %-*s|" % (max(4, (width + 3) // 4), fmt(v, width))
        print(row)


if __name__ == "__main__":
    main()
