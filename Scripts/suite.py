#!/usr/bin/env python3
"""Execute the audited test binaries, keeping the original exit code and seed."""
import os
import subprocess
import sys
import time
from pathlib import Path

stage, directory, seed = sys.argv[1:]
root = Path(directory)
os.environ.update(UBSAN_OPTIONS="halt_on_error=1:print_stacktrace=1",
                  ASAN_OPTIONS="halt_on_error=1", TSAN_OPTIONS="halt_on_error=1")
# Retain isolation evidence in the same record as the runtime checks.
inputs = [f for f in os.environ["SOURCES"].split()
          if Path(f).suffix in {".c", ".h", ".swift"} or f.startswith("build/")]
subprocess.run(["python3", "Scripts/source.py"], check=True)
subprocess.run(["python3", "Scripts/check-boundaries.py", *inputs], check=True)
tests = ["DriverHost", "IPC", "Retire", "Recovery", "OfflineHarness", "DriftMatrix", "RoutePolicy"]
if stage != "thread":
    tests.append("EndToEnd")
else:
    print("SKIP interprocess transport under TSan. Covered separately in Release and ASan+UBSan.")
for test in tests:
    print(f"TEST {test} seed={seed} stage={stage}", flush=True)
    args = [str(root / test), seed]
    if test == "DriftMatrix":
        args.append("0")
    start = time.monotonic()
    try:
        result = subprocess.run(args, timeout=300)
    except subprocess.TimeoutExpired:
        print("FAIL timeout", test, file=sys.stderr)
        sys.exit(124)
    if result.returncode:
        print(f"FAIL {test} seed={seed} exit={result.returncode}", file=sys.stderr)
        sys.exit(1)
    print(f"PASS {test} duration_s={time.monotonic()-start:.4f}", flush=True)
