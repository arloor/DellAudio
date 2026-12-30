"""Exercise the signed wizard's quit request against only a temporary AppKit child."""
import os
import plistlib
import select
import subprocess as sp
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'Scripts'))
import daily as d
from uninstall_ui import quit_dellaudio

ui = Path(sys.argv[1]).resolve(strict=True)
with tempfile.TemporaryDirectory(dir=d.BUILD/'tests') as folder:
    home = Path(folder).resolve()
    app = home/'Applications/DellAudio.app'
    exe = app/'Contents/MacOS/DellAudio'
    exe.parent.mkdir(parents=True)
    (app/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(
        CFBundleIdentifier=d.DAILY, CFBundleExecutable='DellAudio',
        CFBundlePackageType='APPL', LSUIElement=True)))
    d.run('/usr/bin/swiftc', '-O', '-warnings-as-errors', 'Daily/Termination.swift',
          'Tests/Daily/ExitProbe.swift', '-o', exe)
    d.run('/usr/bin/codesign', '-fs', '-', '--timestamp=none', app, stderr=sp.PIPE)
    d.EXECUTABLE = exe
    d.AGENT = home/'no-agent'
    os.environ['CFFIXED_USER_HOME'] = str(home)
    for mode in ('legacy', 'wizard', 'signal', 'update'):
        with sp.Popen([exe, mode], stdout=sp.PIPE) as child:
            try:
                assert select.select([child.stdout], [], [], 5)[0]
                assert child.stdout.readline() == b'ready\n'
                if mode in ('legacy', 'wizard'):
                    assert [p['pid'] for p in d.processes(exe)] == [child.pid]
                    # Correct bundle identifier, wrong installation directory.
                    wrong = dict(os.environ, CFFIXED_USER_HOME=str(home/'other'))
                    assert sp.run([ui, '--quit-menu', str(child.pid)], env=wrong, timeout=3).returncode == 1
                    assert child.poll() is None
                    assert quit_dellaudio(ui, 4)
                elif mode == 'signal':
                    child.terminate()
                assert child.wait(timeout=4) == 0
                assert child.stdout.read().splitlines() == [b'cleanup', b'terminated']
            finally:
                if child.poll() is None:
                    child.kill()
        print('PASS AppKit cleanup and clean exit:', mode)
