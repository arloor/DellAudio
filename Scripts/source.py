"""The default build has no network dependency."""
import hashlib
from pathlib import Path
import subprocess
import zipfile

expected = "860334dfa9e83f2afb749a890ca5a79fc7d3d572d4e116ff9242bec458be4cb0"
archive = Path("build/cache/Apple.zip")
vendor = Path("Vendor/AppleNullAudio")
names = {"LICENSE.txt", "NullAudio.c", "NullAudio-Info.plist", "README.md"}
if archive.exists():
    if hashlib.sha256(archive.read_bytes()).hexdigest() != expected:
        raise SystemExit("FAIL archive changed, review upstream differences")
    with zipfile.ZipFile(archive) as bundle:
        for entry in names:
            if (vendor / entry).read_bytes() != bundle.read(entry):
                raise SystemExit("FAIL upstream differs: " + entry)
    print("PASS Apple ZIP SHA-256", expected)
else:
    print("NOT RUN archive recheck (no cache), verifying pinned extracted files")
subprocess.run(["shasum", "-a", "256", "-c", str(vendor / "SHA256SUMS")], check=True)
