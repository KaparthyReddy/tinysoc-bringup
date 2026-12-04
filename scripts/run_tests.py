#!/usr/bin/env python3
"""run_tests.py - regression runner for tinysoc-bringup.

For every firmware test (build/fw/t_*.hex) it runs the Verilator simulator:
  * sram  : image preloaded into SRAM, boot ROM jumps to it
  * uart  : image sent over the UART to the boot ROM (CRC-checked), like real hardware
plus the boot ROM self-test. Every run uses random register/state initialisation
with its own seed (--seeds N) to flush out uninitialised-state bugs.

  usage: make regress ARGS="--seeds 3 -k iommu"
         python3 scripts/run_tests.py [-j N] [--seeds N] [--no-uart] [-k substr]
"""
import argparse
import concurrent.futures as cf
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FW = ROOT / "build" / "fw"
SIM = ROOT / "build" / "sim" / "Vsoc_top"
LOGS = ROOT / "build" / "logs"
RESULT_RE = re.compile(r"\[TB\] RESULT=(\w+)\s*(.*)")


@dataclass
class Job:
    name: str
    args: list
    timeout: int
    status: str = "?"
    detail: str = ""
    wall: float = 0.0


def make_jobs(a) -> list:
    jobs = []
    base = [f"+BOOTROM_INIT={FW / 'bootrom.hex'}"]
    tests = sorted(p.stem for p in FW.glob("t_*.hex"))
    for seed in range(1, a.seeds + 1):
        rnd = ["+verilator+rand+reset+2", f"+verilator+seed+{seed}"]
        sfx = f"/s{seed}" if a.seeds > 1 else ""
        jobs.append(Job(f"selftest{sfx}", base + rnd + ["+boot_mode=2", f"+max_cycles={a.max_cycles}"],
                        a.timeout))
        for t in tests:
            jobs.append(Job(f"sram:{t}{sfx}",
                            base + rnd + ["+boot_mode=1", f"+SRAM_INIT={FW / (t + '.hex')}",
                                          f"+max_cycles={a.max_cycles}"], a.timeout))
            if not a.no_uart:
                jobs.append(Job(f"uart:{t}{sfx}",
                                base + rnd + ["+boot_mode=0", f"+uart_load={FW / (t + '.bin')}",
                                              f"+max_cycles={a.uart_max_cycles}"], a.timeout * 3))
    if a.k:
        jobs = [j for j in jobs if a.k in j.name]
    return jobs


def run_job(job: Job) -> Job:
    t0 = time.time()
    try:
        p = subprocess.run([str(SIM)] + job.args, capture_output=True, text=True,
                           timeout=job.timeout, cwd=ROOT)
        out, rc = p.stdout + p.stderr, p.returncode
    except subprocess.TimeoutExpired as e:
        raw = e.stdout or ""
        out = (raw.decode(errors="replace") if isinstance(raw, bytes) else raw) + "\n[runner] wall-clock timeout\n"
        rc = 124
    job.wall = time.time() - t0

    LOGS.mkdir(parents=True, exist_ok=True)
    log = LOGS / (job.name.replace(":", "_").replace("/", "_") + ".log")
    log.write_text(out)

    m = RESULT_RE.search(out)
    if rc == 0 and m and m.group(1) == "PASS":
        job.status, job.detail = "PASS", m.group(2).strip()
    else:
        job.status = m.group(1) if m else ("TIMEOUT" if rc == 124 else "CRASH")
        job.detail = (m.group(2).strip() if m else f"exit code {rc}") + f"  (log: {log.relative_to(ROOT)})"
    return job


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--seeds", type=int, default=1, help="random-init seeds per test")
    ap.add_argument("--no-uart", action="store_true", help="skip the UART-boot runs")
    ap.add_argument("-k", default="", help="only jobs whose name contains this text")
    ap.add_argument("--max-cycles", type=int, default=30_000_000)
    ap.add_argument("--uart-max-cycles", type=int, default=80_000_000)
    ap.add_argument("--timeout", type=int, default=180, help="wall-clock seconds per sram run")
    a = ap.parse_args()

    if not SIM.exists() or not any(FW.glob("t_*.hex")):
        print("run `make sim fw` first (or use `make regress`)", file=sys.stderr)
        return 2

    jobs = make_jobs(a)
    if not jobs:
        print("no jobs match", file=sys.stderr)
        return 2
    print(f"running {len(jobs)} simulations on {a.jobs} workers ...")

    t0 = time.time()
    done = []
    with cf.ThreadPoolExecutor(max_workers=a.jobs) as ex:
        for j in ex.map(run_job, jobs):
            done.append(j)
            print(f"  [{j.status:7}] {j.name:30} {j.wall:6.1f}s  {j.detail}")

    failed = [j for j in done if j.status != "PASS"]
    print(f"\n{len(done) - len(failed)}/{len(done)} passed in {time.time() - t0:.1f}s")
    for j in failed:
        log = LOGS / (j.name.replace(":", "_").replace("/", "_") + ".log")
        print(f"\n--- {j.name}: {j.status} ---")
        print("\n".join(log.read_text().splitlines()[-25:]))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
