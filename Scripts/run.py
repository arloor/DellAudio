"""Record a bounded run in a new directory. Never open a device."""
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()

def stamp():
    return dt.datetime.now(dt.timezone.utc).isoformat()

def metadata():
    def out(*argv):
        return subprocess.check_output(argv, text=True, stderr=subprocess.DEVNULL).splitlines()[0]
    return dict(macOS=out("sw_vers", "-productVersion"), arch=out("uname", "-m"),
                sdk=out("xcrun", "--show-sdk-version"),
                clang=subprocess.check_output(["clang", "--version"], text=True).splitlines()[0],
                swift=out("swiftc", "--version"), protocol=1)

def run():
    os.umask(0o077)
    name, seed, limit, *argv = sys.argv[1:]
    if not seed.isdigit() or not 0 <= int(seed) < 2**32:
        raise SystemExit("seed must be an unsigned 32-bit number")
    run_id = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%S.%fZ") + "-" + name
    root = Path("build/reports") / run_id
    root.mkdir(parents=True)
    print("Evidence:", root, flush=True)
    dst = root / "run.json"
    def save():
        temp = dst.with_suffix(".tmp")
        temp.write_text(json.dumps(item, indent=2, ensure_ascii=False) + "\n")
        temp.replace(dst)
    item = dict(stage=name, start=stamp(), status="RUNNING", seed=int(seed), argv=argv,
                timeout_s=int(limit), binary_sha256=digest(argv[0]), metadata=metadata())
    sources = os.getenv("SOURCES", "").split()
    item["sources"] = {s: digest(s) for s in sources}
    save()
    begin = time.monotonic()
    code = 1
    with (root / "stdout.log").open("wb") as stdout, (root / "stderr.log").open("wb") as stderr:
        p = subprocess.Popen(argv, stdout=stdout, stderr=stderr, start_new_session=True)
        item["pid"] = p.pid
        save()
        def interrupt(signum, frame):
            raise KeyboardInterrupt()
        signal.signal(signal.SIGTERM, interrupt)
        try:
            code = p.wait(timeout=int(limit))
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            if p.poll() is None:
                os.killpg(p.pid, signal.SIGTERM)
                try:
                    p.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    os.killpg(p.pid, signal.SIGKILL)
                    p.wait()
            code = 124
    item.update(end=stamp(), duration_s=round(time.monotonic()-begin, 4), exit=code,
                status="PASS" if code == 0 else "FAIL",
                logs={k: digest(root / k) for k in ("stdout.log", "stderr.log")})
    save()
    for line in (root / "stdout.log").read_text(errors="replace").splitlines():
        if not line.startswith("{"):
            print(line)
    if code:
        print((root / "stderr.log").read_text(errors="replace")[-4000:], file=sys.stderr)
    return code

if __name__ == "__main__":
    sys.exit(run())
