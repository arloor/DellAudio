"""Execute only isolated copies of the installer with fake paths, UID and launchd."""
import os
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Scripts'))
from local_common import *
import admin
import shutil
import json
os.umask(0o077)
require(os.geteuid()!=0,'never run this test as root')
package=current(testing=True)
for action in ('install','remove','restart','retire'):
    text=admin.program(package,action)
    run('/bin/bash','-n',input=text,text=True)
    with tempfile.TemporaryDirectory(dir=BUILD/'tests') as temporary:
        run('/usr/bin/osacompile','-o',Path(temporary)/'staged.scpt','-',
            input=admin.prompt(text),text=True)
    if action in ('restart','retire'):
        require('kill -TERM "$pid"' in text and 'killall' not in text,'restart must be exact')

with tempfile.TemporaryDirectory(dir=BUILD/'tests') as temp:
    temp=Path(temp)
    marker=temp/'loaded'
    for dest in (DRV.parent,PLIST.parent,HELP.parent):
        (temp/dest.relative_to('/')).mkdir(parents=True)
    old=temp/'Library/Audio/Plug-Ins/HAL/Unrelated.driver'
    old.mkdir()
    (old/'keep').write_bytes(b'untouched')
    alternate=temp/'prior'
    alternate.mkdir()
    manifest=json.loads((package/'manifest.json').read_bytes())
    for key in FILES:
        dest=alternate/key
        dest.parent.mkdir(parents=True,exist_ok=True)
        shutil.copyfile(package/('Measure' if key=='Agent' else key),dest)
        manifest['files'][key]=sha(dest)
    atomic(alternate/'manifest.json',manifest)
    def execute(action,good=True,fail=False,incoming=package,prior=None,after=None):
        assert action in ('install','remove','replace','retire')
        src=admin.program(incoming,action,prior)
        if action=='retire':
            assert src.count(admin.RESTART)==1
            src=src.replace(admin.RESTART,'false\n' if fail else ':\n')
        if after:
            assert after+'\n' in src
            src=src.replace(after+'\n',after+'\nfalse\n')
        # No live paths, UID changes, real launchd, privilege or process manipulation.
        src=src.replace('/Library',str(temp)+'/Library').replace('cd /\n','cd '+str(temp)+'\n')
        src=src.replace('== 0 ]] || die \'administrator required\'','== '+str(os.getuid())+' ]] || die \'administrator required\'')
        src=src.replace('$(stat -f %u "$1") == 0','$(stat -f %u "$1") == '+str(os.getuid()))
        src=src.replace('chown "root:$2" "$stage/$1"',':')
        src=src.replace('launchctl ','fake_registry ')
        body='''fake_registry() {
   case "$1" in
     print) [[ -e "%s" ]] ;;
     bootstrap) %s && touch "%s" ;;
     bootout) rm -f "%s" ;;
     *) return 65 ;;
   esac
}
'''%(marker,('[[ "$(cat '+str(temp/(HELP/'receipt').relative_to('/'))+')" != '+
             sha(incoming/'manifest.json')+' ]]') if fail and action!='retire' else 'true',marker,marker)
        require('launchctl ' not in src and 'chown ' not in src and 'kill ' not in src and
                '/Library' not in src.replace(str(temp)+'/Library','') and 'sudo ' not in src,
                'real system operation in test')
        r=sp.run(['/bin/bash','-s'],input=body+src,capture_output=True,text=True,timeout=10)
        require((r.returncode==0)==good,action+' unexpected result '+r.stdout[:160]+r.stderr[:200])
        assert (old/'keep').read_bytes()==b'untouched'
    def empty():
        return not any((temp/p.relative_to('/')).exists() for p in (DRV,PLIST,HELP)) and not marker.exists()
    execute('install',False,True)
    require(empty(),'interrupted install left files')
    execute('install')
    require(marker.is_file(),'bootstrap missing')
    for f,(dst,g,mode) in FILES.items():
        item=temp/dst.relative_to('/')
        require(sha(item)==sha(package/f) and stat.S_IMODE(item.stat().st_mode)==int(mode,8),
                'incorrect file or mode '+f)
    execute('install',False)
    def intact(expected):
        require(marker.is_file(),'prior service missing')
        require((temp/(HELP/'receipt').relative_to('/')).read_text()==sha(expected/'manifest.json'),'wrong receipt')
        for key,(dest,_,_) in FILES.items():
            require(sha(temp/dest.relative_to('/'))==sha(expected/key),'unexpected replacement '+key)
    execute('replace',False,incoming=alternate,prior=package,fail=True)
    intact(package)
    steps=['withdrawn='+str(i) for i in range(1,5)]+['published='+str(i) for i in range(1,4)]
    for step in steps:
        execute('replace',False,incoming=alternate,prior=package,after=step)
        intact(package)
    execute('replace',incoming=alternate,prior=package)
    intact(alternate)
    execute('replace',prior=alternate)
    intact(package)
    print('PASS old driver, agent, plist, broker, receipt and registration restored after 8 replacement failures and forward/backward swap')
    item=temp/(HELP/'Agent').relative_to('/')
    original=item.read_bytes()
    item.write_bytes(b'other')
    execute('remove',False)
    require(marker.exists() and item.read_bytes()==b'other','unexpected removal')
    item.write_bytes(original)
    alien=item.parent/'foreign'
    alien.write_bytes(b'other')
    execute('remove',False)
    alien.unlink()
    alien.symlink_to(old)
    execute('remove',False)
    alien.unlink()
    alien.mkdir()
    execute('retire',False)
    alien.rmdir()
    for step in ['    launchctl bootout "$service"',
                 'if ! absent "$driver"; then mv "$driver" "$stage/DellAudio.driver"; fi',
                 'if ! absent "$plist"; then mv "$plist" "$stage/broker.plist"; fi',
                 'mv "$helper" "$stage/helper"']:
        execute('retire',False,after=step)
        intact(package)
    execute('retire',False,fail=True)
    intact(package)
    print('PASS restored registration and all files after four removal failures and rejected audio restart')
    execute('retire')
    require(empty(),'cleanup failed')
    execute('remove')
    execute('install')
    execute('remove')
    require(empty(),'repeat cleanup failed')
print('PASS no-elevation staging: interrupted bootstrap, collisions, signed copy and modes, replacement, extra file, symlink, repeat removal, unrelated driver untouched')
