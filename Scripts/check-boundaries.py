"""Source, imports and arm64 realtime call-graph checks. Run before tests."""
import pathlib
import plistlib
import re
import subprocess
import sys

bad = re.compile(
    r"AudioObject(?:Get|Set|Add|Remove)|AudioDevice(?:Start|Stop|Create|Destroy|Read|Get|Set|Add|Remove)|"
    r"Audio(?:Queue|OutputUnit|HardwareService|ServicesPlay)|AUHAL|kAudioUnitType_Output|"
    r"kAudioUnitSubType_.*Output|kAudioOutputUnitProperty|AVAudio|NSSound|NSWorkspace|NSApplication|"
    r"NSXPC|IOPM|IOServiceOpen|CGDisplay|CGRequest|CGEvent|NSProcessInfo|beginActivity|UserNotification|"
    r"dlopen|dlsym|NSLookupSymbol|posix_spawn|(?<![\w])(?:system|popen|exec[lv]\w*|Process|NSTask|"
    r"launchctl|sudo|afplay|osascript|pmset|caffeinate)\b|xpc_connection|bootstrap_look_up|"
    r"com\.arloor\.dellaudio\.broker|kAudioHardwarePropertyDefault"
)
apple_calls = {
    "AudioComponentFindNext", "AudioComponentInstanceNew", "AudioComponentInstanceDispose",
    "AudioUnitInitialize", "AudioUnitUninitialize", "AudioUnitGetProperty", "AudioUnitSetProperty",
    "AudioUnitSetParameter", "AudioUnitGetParameter", "AudioUnitRender", "AudioUnitReset"
}
realtime_roots = {
    "_DellAudio_GetZeroTimeStamp", "_DellAudio_WillDoIOOperation", "_DellAudio_BeginIOOperation",
    "_DellAudio_DoIOOperation", "_DellAudio_EndIOOperation"
}

def check(ok, reason):
    if not ok:
        raise SystemExit("BOUNDARY FAIL " + reason)

def realtime(binary, roots=None, expected=None, extra=frozenset()):
    # Follow the actual arm64 call graph including tail calls. Reject indirect
    # branches and any non-whitelisted external dependency along these paths.
    assembly = subprocess.check_output(["otool", "-tvV", binary], text=True)
    labels = dict(re.findall(r"(?ms)^(_[\w.]+):\n(.*?)(?=^_[\w.]+:|\Z)", assembly))
    pending = list(roots or realtime_roots)
    visited = set()
    while pending:
        name = pending.pop()
        if name in visited:
            continue
        visited.add(name)
        check(name in labels, "missing realtime symbol " + name)
        for line in labels[name].splitlines():
            check(not re.search(r"\s(?:bl?r(?:aa|ab)?|braa|brab)\s", line), "indirect call " + line)
            match = re.search(r"\sbl?\s+(_[\w.]+|0x[0-9a-f]+)", line)
            if not match:
                continue
            if "symbol stub for:" in line:
                target = line.split("symbol stub for: ")[-1]
                check(target in extra or target in {"_memcpy", "_bzero", "_mach_absolute_time", "___udivti3",
                                 "___floatuntidf", "___stack_chk_fail"}, name + " -> " + target)
            elif match[1].startswith("_"):
                pending.append(match[1])
            else:
                check("\tbl\t" not in line, "unresolved branch " + line)
    check((expected or {"_da_mix", "_da_push", "_da_timestamp"}) <= visited, "incomplete RT traversal")
    print("PASS realtime graph", ", ".join(sorted(visited)))

def audit(path):
    file = pathlib.Path(path)
    source = file.suffix in {".c", ".h", ".swift"}
    driver = file.name in {"DellAudio", "DriverHost"} or "Driver" in file.parts
    experiment = file.name in {"AppleComparison", "AppleVarispeed.c", "VarispeedProbe.c"}
    if source:
        data = file.read_text()
        if "AudioComponentFindNext" in data:
            check(experiment and re.search(
                r"\{kAudioUnitType_FormatConverter,\s*kAudioUnitSubType_Varispeed,\s*"
                r"kAudioUnitManufacturer_Apple,\s*0,\s*0\}", data), path + " converter")
        if driver:
            check(not re.search(r"\b(?:AudioComponent|AudioUnit|dispatch_|pthread_|malloc\(|"
                                r"calloc\(|free\(|printf\()", data), path + " driver")
        if "Service" in file.parts:
            check(not re.search(r"import (?:CoreAudio|AppKit|AudioToolbox|IOKit)", data), path + " imports")
    else:
        data = subprocess.check_output(["nm", "-u", path], text=True)
        libraries = subprocess.check_output(["otool", "-L", path], text=True)
        check(not re.search(r"(?:AppKit|AVFoundation|CoreAudio|CoreAudioKit|IOKit|SwiftUI)\.framework",
                            libraries), path + " linkage")
        check(experiment or "AudioToolbox.framework" not in libraries, path + " audio linkage")
        names = subprocess.check_output(["strings", "-a", path], text=True, errors="replace")
        check("com.arloor.dellaudio.broker" not in names, path + " service name")
        if file.name == "DellAudio":
            info = plistlib.loads((file.parent.parent / "Info.plist").read_bytes())
            check(info == plistlib.loads(pathlib.Path("Driver/Info.plist").read_bytes()), path + " stale plist")
            check(info["AudioServerPlugIn_MachServices"] == ["com.arloor.dellaudio.broker"], path + " services")
            factory = "4ACDA70D-853D-47CF-B69F-2DA65E902A52"
            check(info["CFPlugInFactories"] == {factory: "DellAudio_Create"} and
                  info["CFPlugInTypes"] == {"443ABAB8-E7B3-491A-B985-BEB9187030DB": [factory]},
                  path + " factory")
            check("_DellAudio_Create" in subprocess.check_output(["nm", "-gU", path], text=True), path+" export")
            realtime(path)
    for line in data.splitlines():
        normalized = line if source else line.lstrip("_ ")
        check(not bad.search(normalized), path + " " + line[:160])
        if not source:
            if normalized.startswith("Audio"):
                check(experiment and normalized in apple_calls, path + " " + line)
            if driver:
                check(not re.search(r"^(?:xpc_|Audio|dispatch_|malloc|free|calloc|realloc|pthread_|os_log)",
                                    normalized), path + " " + line)

if __name__ == "__main__":
    check(len(sys.argv) > 1, "empty manifest")
    for entry in sys.argv[1:]:
        audit(entry)
    for probe in ["AudioDeviceStart", "AudioObjectSetPropertyData", "AudioOutputUnitStart",
                  "kAudioUnitType_Output", "dlopen", "system(", "posix_spawn", "IOPMAssertionCreate",
                  "com.arloor.dellaudio.broker", "NSXPCConnection", "caffeinate"]:
        check(bad.search(probe), "negative test " + probe)
    print("PASS boundaries", len(sys.argv) - 1, "inputs, 11 negative controls")
