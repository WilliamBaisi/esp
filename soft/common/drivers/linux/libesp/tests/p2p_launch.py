#!/usr/bin/env python3
# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0
"""Exercise the public launch API with a generated topology and simulated device I/O."""
import itertools
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace as NS

here = Path(__file__).resolve().parent
linux = here.parents[1]
sys.path.insert(0, str(linux.parents[3] / "tools/socgen"))
from socmap_gen import print_soc_defines

NONE, LLC, RECALL, FULL, AUTO = range(5)
# Requested mode, footprint, reuse, expected driver choice before socket fallback.
choices = [(mode, 0, 0, mode) for mode in range(4)] + [
    (AUTO, 31, 2, FULL), (AUTO, 31, 1, RECALL), (AUTO, 32, 2, RECALL),
    (AUTO, 127, 1, RECALL), (AUTO, 128, 2, NONE),
]


def build(directory, coherent):
    tiles = [NS(type="acc", row=y, col=x, has_l2=(x % 2 != y))
             for y in range(2) for x in range(4)]
    config = NS(ncpu=1, nmem=1, contig_alloc_ddr=[0], nacc=len(tiles), coherence=coherent,
                tiles=tiles, cpu_arch="ariane", coh_noc_width=64, dma_noc_width=64)
    soc = NS(noc=NS(rows=2, cols=4), cache_en=NS(get=lambda: int(coherent)))
    with (directory / "soc_defs.h").open("w") as f:
        print_soc_defines(f, config, soc)
    exe = directory / "launch"
    subprocess.run([os.environ.get("CC", "cc"), "-Wall", "-Werror", "-O2", "-ffunction-sections",
                    "-Wl,--gc-sections", "-pthread", f"-I{directory}", f"-I{linux}/include",
                    f"-I{linux.parent}/common/include", here / "p2p_launch.c",
                    linux / "libesp/libesp.c", linux / "test/test.c", "-Wl,--wrap=open",
                    "-Wl,--wrap=close", "-Wl,--wrap=ioctl", "-o", exe], check=True)
    return exe


def run(exe, scenario, cache_mask, src, dst, starts, error="", queries=None, modes=None):
    args = [exe, scenario, str(cache_mask), *map(str, src[:3]), *map(str, dst[:3])]
    result = subprocess.run(args, capture_output=True, text=True, timeout=5)
    lines = result.stdout.splitlines()
    actual = sorted(line for line in lines if line.startswith("START "))
    expected = sorted("START acc.%d %d" % item for item in starts)
    requests = [line for line in lines if line.startswith("QUERY ")]
    run_indices = [i for i, line in enumerate(lines) if line.startswith("START ")]
    query_indices = [i for i, line in enumerate(lines) if line.startswith("QUERY ")]
    if modes is not None:
        for line in lines:
            if line.startswith("MODE "):
                _, name, effective = line.split()
                assert modes[name] == int(effective), (args, line, modes)
    assert actual == expected, (args, result)
    assert result.returncode == bool(error) and error in result.stderr, (args, error, result)
    assert queries is None or queries == len(requests), (args, requests)
    assert len(requests) == len(set(requests)), (args, requests)
    assert not (run_indices and query_indices) or max(query_indices) < min(run_indices), lines


def effective(coherent, has_l2, choice):
    if not coherent:
        return NONE
    return RECALL if choice[3] == FULL and not has_l2 else choice[3]


def main():
    count = 0
    with tempfile.TemporaryDirectory() as work:
        for coherent in (False, True):
            exe = build(Path(work), coherent)
            for mask, src, dst in itertools.product(range(4), choices, choices):
                modes = {"acc.1": effective(coherent, mask & 1, src),
                         "acc.10": effective(coherent, mask & 2, dst)}
                ok = (modes["acc.1"] in (LLC, RECALL)) == (modes["acc.10"] in (LLC, RECALL))
                run(exe, "static", mask, src, dst,
                    [(1, src[0]), (10, dst[0])] if ok else [],
                    "" if ok else "Incompatible native P2P link acc.1 -> acc.10", modes=modes)
                count += 1
        src, dst = choices[NONE], choices[LLC]
        for scenario in ("dynamic", "parallel", "reverse", "multicast"):
            run(exe, scenario, 3, src, dst if scenario != "multicast" else src, [],
                "Incompatible native P2P link")
        run(exe, "dynamic", 3, src, choices[FULL], [(1, NONE), (10, FULL)], queries=2)
        run(exe, "parallel", 3, src, choices[FULL], [(1, NONE), (10, FULL)], queries=2)
        run(exe, "pipelines", 0, src, src, [(1, NONE), (10, NONE), (2, LLC), (3, RECALL)], queries=0)
        run(exe, "memory", 0, src, dst, [(1, NONE), (10, LLC)], queries=0)
        run(exe, "external", 3, src, dst, [(10, LLC)], queries=0)
        run(exe, "old", 0, src, src, [(1, NONE), (10, NONE)], queries=0)
        run(exe, "old", 3, src, choices[FULL], [], "Cannot resolve native P2P mode", queries=1)
        run(exe, "count", 0, src, dst, [], "Invalid P2P peer count", queries=0)
        run(exe, "bad-name", 0, src, dst, [], "Invalid P2P peer name", queries=0)
    print(f"PASS: {count} mode/topology cases and 13 launch-path cases")


if __name__ == "__main__":
    main()
