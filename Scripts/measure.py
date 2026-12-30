"""Read-only, local diagnostics. Never opens a device or starts a player."""
from local_common import *
import statistics
NAMES={
    str(APP/'Contents/MacOS/DellAudio'):'DellAudio Menu',
    str(EQ):'eqMac',
    str(ROLD):'DellAudioRestore',
    str(HELP/'Agent'):'DellAudio Agent',
    str(HELP/'Broker'):'DellAudio Broker',
    '/usr/sbin/coreaudiod':'coreaudiod',
    'Core Audio Driver (eqMac.driver)':'eqMac HAL host',
    'Core Audio Driver (DellAudio.driver)':'DellAudio HAL host',
}
def seconds(cpu):
    total=0
    for n in cpu.split(':'):
        total=total*60+float(n)
    return total

def collect(package):
    rows={}
    for line in capture('/bin/ps','-Aww','-o','pid=,stat=,rss=,time=,comm=').splitlines():
        parts=line.split(None,4)
        if len(parts)!=5 or parts[-1] not in NAMES:
            continue
        pid,state,rss,cpu,name=parts
        rows[pid]=dict(name=NAMES[name],state=state,rssKiB=int(rss),cpuSeconds=seconds(cpu))
    for line in capture(package/'Measure',*rows).splitlines():
        pid,footprint,pageins,wakes=line.split()
        rows[pid].update(footprint=int(footprint),pageins=int(pageins),wakes=int(wakes))
    return rows

def sample(package,duration):
    require(duration.isdecimal() and 2<=int(duration)<=600,'sampling duration must be 2...600 seconds')
    duration=int(duration)
    start=json.loads(capture(package/'Inspect'))
    selected=device(start,start['dOut'])
    label='DellAudio' if start['dOut']==VUID else 'eqMac' if selected['name']==EQ_OUTPUT else 'other'
    records=[]
    then=time.monotonic()
    for i in range(duration+1):
        if i:
            time.sleep(max(0,then+i-time.monotonic()))
        records.append(dict(elapsed=time.monotonic()-then,rows=collect(package)))
    end=json.loads(capture(package/'Inspect'))
    same=start['dOut']==end['dOut'] and start['sOut']==end['sOut']
    try:
        same=same and target(start)['uid']==target(end)['uid']
    except RuntimeError:
        same=False
    wall=records[-1]['elapsed']-records[0]['elapsed']
    summary=[]
    stable=all(set(r['rows'])==set(records[0]['rows']) for r in records)
    print('Route',label,'| duration %.2fs'%wall,'| stable endpoints',same,'| stable process set',stable)
    for pid in records[0]['rows']:
        rows=[r['rows'].get(pid) for r in records]
        if not all(rows):
            continue
        a,b=rows[0],rows[-1]
        if a['name']!=b['name'] or b['cpuSeconds']<a['cpuSeconds']:
            stable=False
            continue
        cpu=100*(b['cpuSeconds']-a['cpuSeconds'])/wall
        foot=statistics.median(r['footprint'] for r in rows)/1048576 if all('footprint' in r for r in rows) else None
        rss=statistics.median(r['rssKiB'] for r in rows)/1024
        summary.append(dict(process=a['name'],pid=int(pid),cpuOneCorePct=cpu,footprintMiB=foot,
                            rssMiB=rss,state=b['state']))
        print('%-22s CPU %6.2f%%  footprint %s  RSS %.2f MiB'%(a['name'],cpu,
                'unavailable' if foot is None else '%.2f MiB'%foot,rss))
    path=PRIVATE/('metrics-'+now()+'.json')
    atomic(path,dict(duration=wall,label=label,stableProcesses=stable,stableEndpoints=same,
                     initialLevel=selected.get('scalar'),initialMute=selected.get('muted'),
                     summary=summary,samples=records))
    print('Read-only diagnostic only. Match media and hardware before comparing. Private samples',path)
