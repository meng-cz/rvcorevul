#!/usr/bin/env python3
"""Run RV64GC module tests, optionally followed by full-core and QEMU tests."""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
LOGS = ROOT / "build" / "ooo-regression"
MAKE = ["make", "--no-print-directory"]


def run(backend, name, suites):
    prefix = "test-rtl-ooo-" if backend == "rtl" else "test-ooo-"
    goals = [prefix + suite for suite in suites]
    log = LOGS / f"{backend}-{name}.log"
    start = time.monotonic()
    with log.open("w") as stream:
        result = subprocess.run(MAKE + ["-k", *goals], cwd=ROOT, stdout=stream,
                                stderr=subprocess.STDOUT)
    passed = result.returncode == 0
    status = "PASS" if passed else "FAIL"
    print(f"{status} {backend:3} {name:10} {time.monotonic()-start:7.1f}s  {log.relative_to(ROOT)}",
          flush=True)
    if not passed:
        tail = log.read_text(errors="replace").splitlines()[-10:]
        print("\n".join(line[:300] for line in tail), file=sys.stderr, flush=True)
    return passed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("modules", nargs="*", help="unit names (default all)")
    parser.add_argument("--list", action="store_true", help="list available unit names")
    parser.add_argument("--backend", choices=("sim", "rtl", "both"), default="sim")
    parser.add_argument("-j", "--jobs", type=int, default=1, help="parallel module tests")
    parser.add_argument("--system", action="store_true", help="also run the full-core suite")
    parser.add_argument("--diff", action="store_true", help="also run QEMU user and system comparisons")
    args = parser.parse_args()
    units = subprocess.check_output(MAKE + ["-s", "list-ooo-units"], cwd=ROOT, text=True).split()
    if args.list:
        print(" ".join(units))
        return 0
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    unknown = sorted(set(args.modules) - set(units))
    if unknown:
        parser.error(f"unknown units {', '.join(unknown)} (see --list)")
    # Each unit owns its build directory. Keep shared full-core builds in one
    # make invocation per backend, even when both optional suites are requested.
    selected = list(dict.fromkeys(args.modules or units))
    backends = ("sim", "rtl") if args.backend == "both" else (args.backend,)
    suites = ["system"] if args.system else []
    if args.diff:
        suites.extend(["diff", "priv-diff"])
    LOGS.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        jobs = [pool.submit(run, backend, unit, [unit])
                for backend in backends for unit in selected]
        passed = sum(job.result() for job in as_completed(jobs))
    print(f"Units passed {passed}/{len(jobs)}", flush=True)
    ok = passed == len(jobs)
    if suites:
        for backend in backends:
            if not run(backend, "full-core", suites):
                ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
