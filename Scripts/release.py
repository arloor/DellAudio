#!/usr/bin/python3
"""Explicit local release only. Never runs on a normal push."""
import argparse
from version import *

REPO='arloor/DellAudio'
NOTES='''Apple Silicon · macOS 14.4 及以上。下载 DMG，双击 DellAudio Installer。无需编译。
未公证：若系统提示无法验证，请点「完成」，再到「系统设置 → 隐私与安全性 → 仍要打开」。安装器会清理安装应用的隔离属性。
仅当确认来自本仓库，且安装后的菜单程序仍被拦截时使用：
```
xattr -dr com.apple.quarantine "$HOME/Applications/DellAudio.app"
```
升级前请将仍使用 DellAudio 的媒体或提示音切到其他设备并退出 DellAudio。管理员授权后可能重启 Core Audio。升级后重新选择 DellAudio 即可开始转发，初始音量为 5%。
'''

def main():
    os.chdir(ROOT)
    p=argparse.ArgumentParser(description=__doc__)
    mode=p.add_mutually_exclusive_group(required=True)
    mode.add_argument('--dry-run',action='store_true')
    mode.add_argument('--publish',action='store_true')
    p.add_argument('--version',help='advance VERSION and commit only that file')
    p.add_argument('--notes',help='release highlights (required to publish)')
    a=p.parse_args()
    current=version()
    v=a.version or current
    require(re.fullmatch(PATTERN,v) and version_key(v)>=version_key(current),'invalid version or downgrade')
    tag='v'+v
    flags=['--prerelease','--latest=false'] if '-' in v else ['--latest']
    print(REPO,tag,' '.join(flags),'DMG + ZIP + SHA256SUMS',flush=True)
    if a.dry_run:
        print('Preview only; no commit, tag, push or release. Current build:',stamp()[0])
        return
    require(a.notes and a.notes.strip(),'provide --notes with release highlights')
    require(capture('git','branch','--show-current').strip()=='main' and not capture('git','status','--porcelain'),
            'publish only from a clean main branch')
    require(capture('git','remote','get-url','--push','origin').strip() in
            ('git@github.com:'+REPO+'.git','https://github.com/'+REPO+'.git','https://github.com/'+REPO),'unexpected origin')
    require(capture('gh','repo','view',REPO,'--json','nameWithOwner','--jq','.nameWithOwner').strip()==REPO,'GitHub access')
    tags=capture('git','ls-remote','--tags','--refs','origin','v*').splitlines()
    published=[row.split('refs/tags/v')[1] for row in tags]
    require(all(version_key(old)<version_key(v) for old in published if re.fullmatch(PATTERN,old)),'remote version exists or is newer')
    require(tag not in capture('gh','api','--paginate',f'repos/{REPO}/releases','--jq','.[].tag_name').splitlines(),
            'release exists')
    if v!=current:
        (ROOT/'VERSION').write_text(v+'\n')
        run('git','commit','-m','chore: release '+tag,'--','VERSION')
    head=capture('git','rev-parse','HEAD').strip()
    run('make','offline-check','daily-check','update-check')
    if capture('git','tag','-l',tag).strip():
        require(capture('git','cat-file','-t','refs/tags/'+tag).strip()=='tag' and
                capture('git','rev-parse',tag+'^{}').strip()==head,'existing local tag differs')
    else:
        run('git','tag','-a',tag,head,'-m','Release DellAudio '+tag)
    run('make','package-installer')
    require(stamp()[0]==v and capture('git','rev-parse','HEAD').strip()==head,'checkout changed')
    folder=BUILD/'distribution'/v
    run('/usr/bin/shasum','-a','256','-c','SHA256SUMS',cwd=folder)
    run('build/UpdateTests',folder/'DellAudio-macos-arm64.zip',v)
    run('git','push','--atomic','origin',head+':refs/heads/main','refs/tags/'+tag)
    run('gh','release','create',tag,'--repo',REPO,'--verify-tag','--title','DellAudio '+tag,
        '--notes',a.notes+'\n\n'+NOTES,'--generate-notes',*flags,
        folder/'DellAudio-macos-arm64.dmg',folder/'DellAudio-macos-arm64.zip',folder/'SHA256SUMS')

if __name__=='__main__':
    main()
