#!/usr/bin/env python3
"""Runs loader.bin in a Chip32 simulator for every kind of launch.

Usage: test_loader.py SIMULATOR [ROM...]
SIMULATOR is agg23/openfpga-chip32-sim with chip32-sim.patch applied
(target/debug/loader-test). Extra ROMs are only checked for their bitstream.
"""
import json, os, re, subprocess, sys, tempfile
from pathlib import Path

here = Path(__file__).resolve().parent
sim, extra = sys.argv[1], sys.argv[2:]
FULL, SENSOR = 0, 1
fails = 0

def run(code=None, files=(4, 10, 11), size=0x1000, fail=None, rom=None):
    with tempfile.TemporaryDirectory() as d:
        d = Path(d)
        slots = [{"id": s, "filename": str(d / f"slot{s}")} for s in (1, 4, 10, 11)]
        (d / "data.json").write_text(json.dumps({"data": {"data_slots": slots}}))
        if rom:
            os.symlink(Path(rom).resolve(), d / "slot1")
        elif code is not None:
            data = bytearray(0x1000); data[0xAC:0xB0] = code.encode()
            (d / "slot1").write_bytes(data[:size])
        for s in files: (d / f"slot{s}").write_bytes(b"x" * 16)
        env = dict(os.environ, DIRTY="1", **({"FAIL_SLOT": str(fail)} if fail else {}))
        out = subprocess.run([sim, here / "loader.bin", d / "data.json"], env=env, capture_output=True, text=True, timeout=20).stdout
    loads = [int(x) for x in re.findall(r"Loading file (\d+) into FPGA ok", out)]
    return dict(end=re.search(r"END (\w+)", out)[1], core=int(m[1]) if (m := re.search(r"core=Some\((\d+)\)", out)) else None,
                loads=loads, host="command 0x4002" in out, stack=out.rstrip().endswith("sp=0"), out=out)

def check(name, r, core, loads, end="success"):
    global fails
    ok = r["end"] == end and r["core"] == core and r["loads"] == loads and r["host"] == (end == "success") and (end != "success" or r["stack"])
    fails += not ok
    print("ok:  " if ok else "FAIL:", name)
    if not ok: print(r["out"])

ALL = [1, 4, 10, 11]
for c in ("KYGE", "KYGJ", "KYGP", "RZWE", "RZWJ", "KHPJ", "XEDT"):
    check(f"{c} uses the sensor build", run(c), SENSOR, ALL)
for c in ("BPEE", "AXVE", "BPRE", "KYXE", "KHAE", "RZAE", "XEAE", "AZWE", "\0\0\0\0", "GYKE"):
    check(f"{c!r} uses the full build", run(c), FULL, ALL)
check("no save yet", run("KYGP", files=(4,)), SENSOR, [1, 4])
check("no BIOS file", run("BPEE", files=(10, 11)), FULL, [1, 10, 11])
check("ROM shorter than a header", run("KYGP", size=0x40), FULL, ALL)
check("ROM ends inside the game code", run("KYGP", size=0xAE), FULL, ALL)
check("Play Cartridge (no ROM file)", run(files=(4,)), FULL, [4])
opened = "could not be loaded" in run(files=(4,))["out"]
fails += opened; print("FAIL:" if opened else "ok:  ", "Play Cartridge never opens the empty ROM slot")
check("ROM fails to load", run("BPEE", fail=1), FULL, [], "failure")
check("save fails to load: does not start", run("BPEE", fail=10), FULL, [1, 4], "failure")
check("BIOS fails to load", run("BPEE", fail=4), FULL, [1], "failure")
for rom in extra:
    r = run(rom=rom); print(f"      {Path(rom).name}: core {r['core']}")

# the list has to match the games the FPGA enables its sensors for
sv = (here / "../src/fpga/core/cart_quirks.sv").read_text()
fpga = {m[1][:3] for m in re.finditer(r'== "(\w{3,4})"\)[^\n]*(?:tilt_quirk|gyro_quirk|sensor_diag)\s*<= 1', sv)}
asm = {"".join(chr(int(x, 16)) for x in m) for m in re.findall(r"^sensor_game\(0x(\w\w), 0x(\w\w), 0x(\w\w)\)", (here / "loader.asm").read_text(), re.M)}
print("ok:  " if fpga == asm else "FAIL:", "same games as cart_quirks.sv", sorted(asm), "" if fpga == asm else sorted(fpga)); fails += fpga != asm
print(f"DONE fails={fails}"); sys.exit(bool(fails))
