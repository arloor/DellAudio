from local_common import *

NUMBER = r'(?:0|[1-9][0-9]*)'
PATTERN = rf'{NUMBER}\.{NUMBER}\.{NUMBER}(?:-alpha\.[1-9][0-9]*)?'

def version():
    v=(ROOT/'VERSION').read_text().strip()
    require(re.fullmatch(PATTERN,v),'expected X.Y.Z or X.Y.Z-alpha.N')
    return v

def version_key(v):
    core=v.split('+',1)[0]
    require(re.fullmatch(PATTERN,core),'unknown release version')
    numbers,_,alpha=core.partition('-alpha.')
    return (*map(int,numbers.split('.')),not alpha,int(alpha or 0))

def stamp():
    v=version()
    rev=capture('git','rev-parse','--short=12','HEAD').strip()
    dirty=bool(capture('git','status','--porcelain'))
    tag='v'+v
    if dirty or tag not in capture('git','tag','--points-at','HEAD').split():
        prev=sp.run(['git','describe','--tags','--abbrev=0','--match','v[0-9]*'],capture_output=True,text=True)
        count=capture('git','rev-list','--count',prev.stdout.strip()+'..HEAD' if not prev.returncode else 'HEAD').strip()
        v+=f'+dev.{count}.g{rev}'+('.dirty' if dirty else '')
    return v,f'DellAudio {v} ({rev}, {now()}, macOS arm64)'
