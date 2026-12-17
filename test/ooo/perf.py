"""Compare cores or simulation backends at the same CoreMark completion store."""
import os
import re
import subprocess
import sys


def measure(sim, image):
    env = dict(os.environ, COREMARK_BIN=image)
    env.pop("OOO_IMAGE", None)
    log = subprocess.check_output([sim], env=env, text=True, timeout=900)
    print(log, end="")
    record = next(line for line in log.splitlines() if line.startswith("COREMARK_SIM_RESULT "))
    result = dict(re.findall(r"(\w+)=(\S+)", record))
    result["ooo"] = next((line for line in log.splitlines() if line.startswith("OOO ")), "")
    result["lsu"] = next((line for line in log.splitlines() if line.startswith("LSU ")), "")
    result["bpu"] = next((line for line in log.splitlines() if line.startswith("BPU ")), "")
    return result


def compare_backends(image, sim, rtl):
    native = measure(sim, image)
    verilated = measure(rtl, image)
    for key in ("magic", "cycles", "instret", "branch_predictions",
                "branch_mispredictions", "btb_hits", "ooo", "lsu", "bpu"):
        if not native[key] or native[key] != verilated[key]:
            raise SystemExit(f"CoreMark {key} mismatch: {native[key]} vs {verilated[key]}")
    ratio = float(verilated["wall_seconds"]) / float(native["wall_seconds"])
    print(f"PASS same CoreMark counters, wall time ratio (Verilator / vulsim)={ratio:.2f}")


def compare_predictors(image, simulators):
    print(f"Image {image}", flush=True)
    rows = []
    reference = None
    for name, sim in zip(("baseline", "btb", "btb+ras", "btb+ras+tage"), simulators, strict=True):
        m = measure(sim, image)
        boundary = m["magic"], m["instret"], m["branch_predictions"]
        if reference is None:
            reference = boundary
            base_cycles = int(m["cycles"])
        if reference != boundary:
            raise SystemExit(f"{name} completion or retirement mismatch {boundary} vs {reference}")
        bpu = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", m["bpu"])}
        if (bpu["predictions"] != int(m["branch_predictions"]) or
                bpu["misses"] != int(m["branch_mispredictions"]) or
                bpu["hits"] != int(m["btb_hits"])):
            raise SystemExit(f"{name} inconsistent prediction statistics")
        cycles = int(m["cycles"])
        accuracy = 100 * (1 - bpu["misses"] / bpu["predictions"])
        mpki = bpu["misses"] * 1000 / int(m["instret"])
        reduction = 100 * (1 - cycles / base_cycles)
        rows.append(f"{name:14} {cycles:9} {bpu['misses']:7} {accuracy:8.3f}% {mpki:7.3f} "
                    f"{bpu['direction_misses']:9} {bpu['indirect_misses']:8} {reduction:8.2f}%")
    print("frontend          cycles  misses  accuracy    MPKI direction indirect    saved")
    print("\n".join(rows))


if __name__ == "__main__":
    if sys.argv[1] == "--bpu":
        for image in sys.argv[2:4]:
            compare_predictors(image, sys.argv[4:])
        sys.exit(0)
    if sys.argv[1] == "--rtl":
        _, _, image, sim, rtl = sys.argv
        compare_backends(image, sim, rtl)
        sys.exit(0)
    _, image, baseline, ooo = sys.argv
    old = measure(baseline, image)
    new = measure(ooo, image)
    # The original core signals MMIO from MEM, one stage before writeback.
    if old["magic"] != new["magic"] or int(old["instret"]) + 1 != int(new["instret"]):
        raise SystemExit("CoreMark completion or retirement boundary mismatch")
    ratio = int(old["cycles"]) / int(new["cycles"])
    print(f"Same image, instructions before completion store={old['instret']}, "
          f"cycle ratio (five-stage / OOO)={ratio:.3f}")
