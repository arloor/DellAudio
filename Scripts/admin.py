"""Generate single-use, fixed-path transactions. Only authorize() can elevate.
The elevated process reads no executables, commands or paths from the user's disk.
"""
from local_common import *
import base64
import shlex
import sys

def quote(value):
    return shlex.quote(str(value))

def installed_checks(manifest):
    script=r'''
owned_dir "$helper"
regular "$helper/receipt" && [[ $(cat "$helper/receipt") == "$receipt" ]] || die 'no matching receipt'
for root in "$helper" "$driver"; do
    if ! absent "$root"; then
        owned_dir "$root"
        [[ -z $(find "$root" -type l -print) ]] || die 'symbolic link in installed payload'
        [[ -z $(find "$root" ! -type d ! -type f -print) ]] || die 'unknown installed entry'
    fi
done
'''
    for f,(dst,g,mode) in FILES.items():
        digest=manifest['files'][f]
        require(re.fullmatch('[0-9a-f]{64}',digest),'bad digest')
        script+='if ! absent '+quote(dst)+'; then matches '+quote(dst)+' '+digest+" || die 'installed file changed'; fi\n"
    # Never delete unrecognized files or directories added to these trees.
    for root in [DRV,HELP]:
        names=[str(dest) for dest,g,mode in FILES.values() if root in dest.parents]
        if root==HELP:
            names.append(str(HELP/'receipt'))
        dirs={str(p) for name in names for p in Path(name).parents if p==root or root in p.parents}
        for kind,paths in [('f',names),('d',sorted(dirs))]:
            conditions=' '.join('! -path '+quote(x) for x in paths)
            script+='if ! absent '+quote(root)+'; then unknown=$(find '+quote(root)+' -type '+kind+' '+conditions+" -print); [[ -z $unknown ]] || die 'unknown installed entry'; fi\n"
    return script

RESTART=r'''pid=$(launchctl print system/com.apple.audio.coreaudiod | awk '$1=="pid" && $2=="=" {print $3; exit}')
[[ "$pid" =~ ^[1-9][0-9]*$ ]] || die 'coreaudiod PID'
[[ $(ps -p "$pid" -o uid=,comm= | awk '{print $1,$2}') == "$(id -u _coreaudiod) /usr/sbin/coreaudiod" ]] || die 'unexpected audio service'
kill -TERM "$pid"
'''

def program(package,action,prior=None):
    require(action in ('install','remove','retire','restart','replace'),'admin action')
    raw=(package/'manifest.json').read_bytes()
    manifest=json.loads(raw)
    require(set(manifest['files'])==set(FILES)|{'Inspect','Control','Identity','Untrusted','Measure'},'bad file list')
    receipt=hashlib.sha256(raw).hexdigest()
    stage=HELP.parent/('.'+LABEL+'-'+receipt[:20])
    script=r'''set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd /
die() { printf '%s\n' "$*" >&2; exit 1; }
[[ $EUID == 0 ]] || die 'administrator required'
regular() { [[ ! -L "$1" && -f "$1" && $(stat -f %u "$1") == 0 && $(stat -f %l "$1") == 1 ]]; }
owned_dir() {
    [[ ! -L "$1" && -d "$1" && $(stat -f %u "$1") == 0 ]] || die 'untrusted parent'
    mode=$(stat -f %Lp "$1")
    (( (8#$mode & 0022) == 0 )) || die 'writable parent'
}
digest() { shasum -a 256 "$1" | awk '{print $1}'; }
matches() { regular "$1" && [[ $(digest "$1") == "$2" ]]; }
absent() { [[ ! -L "$1" && ! -e "$1" ]]; }
for p in /Library /Library/Audio /Library/Audio/Plug-Ins /Library/Audio/Plug-Ins/HAL /Library/LaunchDaemons /Library/PrivilegedHelperTools; do
    owned_dir "$p"
done
'''
    if action=='restart':
        return script+RESTART
    script+=''.join(key+'='+quote(value)+'\n' for key,value in
                    [('stage',stage),('driver',DRV),('helper',HELP),('plist',PLIST),
                     ('service','system/'+BROKER),('receipt',receipt)])
    script+=r'''stage=$(mktemp -d "$stage.XXXXXXXX")
owned_dir "$stage"
[[ $(stat -f %Lp "$stage") == 700 ]] || die 'unsafe temporary directory'
trap 'rm -rf "$stage"' EXIT
'''
    if action in ('install','replace'):
        if action=='install':
            script+=r'''for p in "$driver" "$helper" "$plist"; do absent "$p" || die 'destination already present'; done
if launchctl print "$service" >/dev/null 2>&1; then die 'broker label already registered'; fi
'''
        else:
            require(prior and prior!=package,'two exact releases required')
            previous=json.loads((prior/'manifest.json').read_text())
            script+='receipt='+sha(prior/'manifest.json')+'\n'+installed_checks(previous)
            for dest,group,mode in FILES.values():
                script+='regular '+quote(dest)+" || die 'missing installed file'\n"
            script+='receipt='+receipt+'\n'
            script+='launchctl print "$service" >/dev/null || die "previous broker not loaded"\n'
        script+=r'''mkdir -m 755 "$stage/helper" "$stage/DellAudio.driver"
mkdir -m 755 "$stage/DellAudio.driver/Contents"
mkdir -m 755 "$stage/DellAudio.driver/Contents/"{MacOS,Resources,_CodeSignature}
payload() {
    base64 -D > "$stage/$1"
    chown "root:$2" "$stage/$1"
    chmod "$3" "$stage/$1"
    matches "$stage/$1" "$4" || die 'payload verification'
}
'''
        for f,(dst,g,mode) in FILES.items():
            name='helper/'+f if dst.parent==HELP else f
            encoded=base64.encodebytes((package/f).read_bytes()).decode('ascii')
            digest=manifest['files'][f]
            require(sha(package/f)==digest and re.fullmatch('[0-9a-f]{64}',digest),'package changed')
            script+="payload "+quote(name)+" "+g+" "+mode+" "+digest+" <<'END_PAYLOAD'\n"+encoded+"END_PAYLOAD\n"
        script+=r'''printf '%s' "$receipt" > "$stage/helper/receipt"
chmod 0644 "$stage/helper/receipt"
codesign --verify --strict "$stage/DellAudio.driver"
codesign --verify --strict "$stage/helper/Broker"
codesign --verify --strict "$stage/helper/Agent"
plutil -lint "$stage/com.arloor.dellaudio.broker.plist" "$stage/DellAudio.driver/Contents/Info.plist"
# Publish the driver last. No half-copied bundles in HAL's search path.
published=0
withdrawn=0
undo() {
    local error=$?
    trap - EXIT
    set +e
    if (( published >= 3 )); then mv "$driver" "$stage/DellAudio.driver" || exit 78; fi
    if (( published >= 2 )); then
        if launchctl print "$service" >/dev/null 2>&1; then launchctl bootout "$service" || exit 78; fi
        mv "$plist" "$stage/com.arloor.dellaudio.broker.plist" || exit 78
    fi
    if (( published >= 1 )); then mv "$helper" "$stage/helper" || exit 78; fi
    if (( withdrawn >= 4 )); then mv "$stage/old-helper" "$helper" || exit 79; fi
    if (( withdrawn >= 3 )); then mv "$stage/old.plist" "$plist" || exit 79; fi
    if (( withdrawn >= 2 )); then mv "$stage/old.driver" "$driver" || exit 79; fi
    if (( withdrawn >= 1 )); then launchctl bootstrap system "$plist" || exit 79; fi
    rm -rf "$stage"
    exit "$error"
}
trap undo EXIT
'''
        if action=='replace':
            script+=r'''launchctl bootout "$service"
withdrawn=1
mv "$driver" "$stage/old.driver"
withdrawn=2
mv "$plist" "$stage/old.plist"
withdrawn=3
mv "$helper" "$stage/old-helper"
withdrawn=4
'''
        script+=r'''mv "$stage/helper" "$helper"
published=1
mv "$stage/com.arloor.dellaudio.broker.plist" "$plist"
published=2
launchctl bootstrap system "$plist"
mv "$stage/DellAudio.driver" "$driver"
published=3
[[ $(cat "$helper/receipt") == "$receipt" ]] || die 'new receipt mismatch'
launchctl print "$service" >/dev/null || die 'new broker registration failed'
trap 'rm -rf "$stage"' EXIT
printf '%s\n' 'Installed. No routing or playback requested.'
'''
    else:
        script+='if absent "$driver" && absent "$helper" && absent "$plist"; then exit 0; fi\n'
        script+=installed_checks(manifest)
        script+=r'''registered=0
restore() {
    local error=$?
    trap - EXIT
    echo "Removal interrupted; restoring from $stage" >&2
    for pair in helper:helper broker.plist:plist DellAudio.driver:driver; do
        name=${pair%:*}
        dest=${pair#*:}
        if ! absent "$stage/$name"; then
            absent "${!dest}" && mv "$stage/$name" "${!dest}" || exit 79
        fi
    done
    if (( registered )) && ! launchctl print "$service" >/dev/null 2>&1; then
        launchctl bootstrap system "$plist" || exit 79
    fi
    rmdir "$stage"
    exit "$error"
}
trap restore EXIT
if launchctl print "$service" >/dev/null 2>&1; then
    regular "$plist" || die 'unrecognized broker'
    registered=1
    launchctl bootout "$service"
fi
if ! absent "$driver"; then mv "$driver" "$stage/DellAudio.driver"; fi
if ! absent "$plist"; then mv "$plist" "$stage/broker.plist"; fi
mv "$helper" "$stage/helper"
if launchctl print "$service" >/dev/null 2>&1; then die 'broker still registered'; fi
'''
        if action=='retire':
            script+=RESTART
        script+=r'''trap - EXIT
rm -rf "$stage"
printf '%s\n' 'Project files removed.'
'''
    return script

def prompt(script):
    data=base64.b64encode(script.encode()).decode()
    require(len(data)<720000,'payload too large for a single admin prompt')
    # Pass all data by value. No root shell loads a mutable script or path.
    return ('do shell script "/usr/bin/printf %s '+data+
            ' | /usr/bin/base64 -D | /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/bash -s" with administrator privileges\n')

def authorize(package,action,prior=None):
    require(os.geteuid()!=0,'run the controller as the logged-in user')
    if action=='retire':
        # The privileged script independently binds every hash to the root receipt.
        require(package==STATE and (HELP/'receipt').read_text()==sha(STATE/'manifest.json') and
                not json.loads((STATE/'manifest.json').read_bytes()).get('fixture'),'卸载清单与系统回执不符')
    else:
        require(package.parent==BUILD/'local' and not verify(package)['fixture'],
                'only a verified local package can request installation changes')
    protected()
    script=program(package,action,prior)
    if action=='replace':
        script='set -eu\n(\n'+script+'\n)\n(\n'+program(package,'restart')+'\n)\n'
    run('/bin/bash','-n',input=script,text=True)
    if not getattr(sys,'frozen',False) and sys.stdin.isatty():
        run('/usr/bin/sudo','/usr/bin/env','-i','PATH=/usr/bin:/bin:/usr/sbin:/sbin','/bin/bash','-s',
            input=script,text=True)
    else:
        run('/usr/bin/osascript','-',input=prompt(script),text=True)
