"""Exercise the clean installation transaction against only a temporary filesystem.
No subprocess here can contact a launchd job, change audio, or ask for privileges."""
import sys
import copy
import contextlib
import io
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Scripts'))
from local_common import *
import daily as d
import admin
import upgrade as u
import removal
import shutil
os.umask(0o077)
require(os.getuid()!=0,'user-only test')
package=current(testing=True)
m=json.loads((package/'manifest.json').read_text())
if m['fixture']:
    try:
        d.checked_release(package)
        raise AssertionError('accepted a test package')
    except RuntimeError as error:
        assert str(error)=='fixture packages cannot be installed'
    print('PASS fixture rejected before device inspection or elevation')
def reject(*a,**k): raise AssertionError((a,k))
def validate(bundle,metadata):
    require(bundle.is_relative_to(tmp) and app_files(bundle)==metadata['appFiles'],'foreign menu')
    return True
d.verify_app=validate
def clear(path):
    assert path.is_relative_to(tmp) and path.name==APP.name
d.clear_quarantine=clear
d.capture=d.processes=d.run=d.inventory=d.loaded=d.control=d.observe=d.installed=reject
admin.authorize=reject

def exercise(incident,model,upgrade=False):
    global tmp
    with tempfile.TemporaryDirectory(dir=BUILD/'tests') as folder,contextlib.redirect_stdout(io.StringIO()):
        tmp=Path(folder)
        d.package=package
        d.manifest=m
        d.STATE=tmp/'support/DellAudio'
        d.STATE.parent.mkdir()
        d.BUILD=tmp/'missing-build'
        d.PRIVATE=tmp/'private'
        d.PRIVATE.mkdir(mode=0o700)
        d.APP=tmp/'Applications/DellAudio.app'
        d.LOGIN=tmp/'agents'/(DAILY+'.plist')
        d.EXECUTABLE=d.APP/'Contents/MacOS/DellAudio'
        d.APP.parent.mkdir()
        d.LOGIN.parent.mkdir()
        d.HELP=tmp/'help'
        d.DRV=tmp/'driver'
        d.PLIST=tmp/'broker.plist'
        d.AGENT=d.HELP/'Agent'
        d.BASE=d.STATE/'baseline.json'
        d.JOURNAL=d.STATE/'transaction.json'
        d.ACK=d.STATE/'menu-ready.json'
        d.ACTION_LOG=d.STATE/'actions.log'
        d.journal={'active':False}
        display=dict(name=model,uid='fixture.display',transport=DPORT,alive=True,streams=1,
                     channels=2,hz=48000,inputs=0)
        speaker=dict(name='builtin',uid='fixture.builtin',scalar=1,muted=False,alive=True,streams=1)
        phones=dict(speaker,name='外置耳机',uid='fixture.phones',scalar=.375)
        sample=dict(dOut=phones['uid'],sOut=speaker['uid'],microphone='fixture.input',
                    devices=[display,phones,speaker],console=os.getuid(),user=os.getuid(),agentLoaded=False)
        environment(sample)
        environment(dict(sample,sOut=phones['uid'],devices=[display,phones]))
        environment(dict(sample,dOut=speaker['uid'],sOut=display['uid']))
        for change in (dict(dOut=VUID),dict(sOut=VUID),dict(sOut='fixture.input'),dict(agentLoaded=True),
                       dict(console=0),dict(devices=[phones,speaker]),
                       dict(devices=[display,phones,speaker,dict(display,uid='other')]),
                       dict(devices=[dict(display,name='DELL Other'),phones,speaker]),
                       dict(devices=[dict(display,hz=44100),phones,speaker])):
            try:
                environment(dict(sample,**change))
                raise AssertionError('unexpected enrollment')
            except RuntimeError:
                pass
        record=d.baseline_record(sample)
        assert 'builtinUID' not in record and record['targetUID']==display['uid']
        atomic(d.PRIVATE/'initial.json',dict(sample,microphone='previous.input',dOut=display['uid']))
        world=dict(registered=False,observed=False,visible=False,steps=[])
        d.virtual_present=lambda:world['visible']
        d.environment=environment
        d.snapshot=lambda p:copy.deepcopy(sample)
        d.preflight=lambda p,save:copy.deepcopy(sample)
        d.inventory=lambda:{k:copy.deepcopy(sample[k]) for k in ('dOut','sOut','microphone','devices')}
        d.until=lambda f,t=10:f()
        def processes(path):
            if path!=d.EXECUTABLE or not world['registered'] or world.get('quit'): return []
            world['seen']=world.get('seen',0)+1
            if incident=='crash' and world['seen']>1: return []
            return [dict(pid=123,state='S')]
        d.processes=processes
        d.loaded=lambda l,domain=GUI: ((l==DAILY and world['registered']) or
                                       (l==BROKER and domain=='system' and d.PLIST.exists()))
        receipt=d.HELP/'receipt'
        d.receipt=lambda:receipt.is_file() and receipt.read_text()==sha(package/'manifest.json')
        d.receipt_matches=lambda p,h:p==receipt and p.is_file() and p.read_text()==h
        def installed():
            assert d.receipt()
            if incident=='receipt': raise RuntimeError('receipt')
        d.installed=installed
        prior=tmp/'previous'
        def change(new,action,existing=None):
            if action=='replace':
                assert upgrade and ((new,existing)==(package,prior) or (new,existing)==(prior,package))
                world['steps'].append('upgrade' if new==package else 'rollback')
                if incident=='cancel' and new==package: raise RuntimeError('cancel')
                assert receipt.read_text()==sha(existing/'manifest.json')
                receipt.write_text(sha(new/'manifest.json'))
                world['visible']=True
                if incident=='restart' and new==package: raise RuntimeError('restart')
                return
            assert new==(d.STATE if action=='retire' else package)
            world['steps'].append(action)
            if action=='install':
                assert d.original_ok() and not d.PLIST.exists()
                if incident=='cancel': raise RuntimeError('cancel')
                d.HELP.mkdir()
                d.DRV.mkdir()
                d.PLIST.touch()
                receipt.write_text(sha(package/'manifest.json'))
                world['visible']=incident!='restart'
            elif action in ('remove','retire'):
                assert d.receipt()
                if world.get('cancelRemoval'): raise RuntimeError('cancelRemoval')
                receipt.unlink()
                d.HELP.rmdir()
                d.DRV.rmdir()
                d.PLIST.unlink()
                world['visible']=world.get('stale',False)
            elif action=='restart':
                assert incident=='restart'
                raise RuntimeError('restart')
            else: reject(action)
        d.admin.authorize=change
        def recover():
            assert d.original_ok()
            if d.receipt() and incident=='route-restart': raise RuntimeError('route-restart')
        d.recover_after_restart=recover
        def observe():
            assert not d.LOGIN.exists() and not d.APP.exists()
            assert not d.processes(d.AGENT) and d.receipt()
            if incident=='observe': raise RuntimeError('observe')
            world['observed']=True
        d.observe=observe
        def call(exe,action,*rest,**opts):
            if exe=='/usr/bin/defaults':
                assert rest[0]==DAILY and prefs.is_relative_to(tmp)
                if action=='export': return sp.CompletedProcess([],0,stdout=prefs.read_bytes())
                if action=='delete': return prefs.unlink()
                if action=='import': return atomic(prefs,opts['input'])
                reject(exe,action)
            assert exe=='/bin/launchctl' and world['observed']
            if action=='bootstrap':
                assert rest==(GUI,d.LOGIN) and not world['registered']
                assert plistlib.loads(d.private_file(d.LOGIN))==d.login_item()
                assert json.loads(d.private_file(d.STATE/'installation.json'))==d.baseline_record(sample)
                if incident=='bootstrap': raise RuntimeError('bootstrap')
                world['registered']=True
                event=dict(receipt=sha(package/'manifest.json'),build=m['build'],pid='123')
                if incident=='ack': event['pid']='555'
                atomic(d.ACK,event)
            elif action=='bootout':
                assert rest==(GUI+'/'+DAILY,) and world['registered']
                world['registered']=False
            else: reject(exe,action)
        d.run=call
        def capture_job(exe,a,b):
            assert (exe,a,b)==('/bin/launchctl','print',GUI+'/'+DAILY)
            return 'program = '+str(d.EXECUTABLE)+'\npath = '+str(d.LOGIN)
        d.capture=capture_job
        if upgrade:
            for key in ('STATE','APP','LOGIN','HELP','loaded','processes','run','capture','verify_app'):
                setattr(u,key,getattr(d,key))
            u.verify=lambda p:m
            prior.mkdir()
            atomic(prior/'manifest.json',dict(build=prior.name))
            d.HELP.mkdir()
            d.PLIST.touch()
            d.DRV.mkdir()
            receipt.write_text(sha(prior/'manifest.json'))
            d.STATE.mkdir(mode=0o700)
            if incident: atomic(d.STATE/'sentinel',b'untouched')
            else: atomic(d.STATE/'installation.json',record)
            atomic(d.STATE/'takeover.json',False)
            atomic(d.STATE/'lease.json',dict(build=prior.name,ownsLegacy=False,helper=False,reverting=False))
            d.copy_app()
        try:
            if upgrade:
                u.replace(prior,sample)
            else:
                d.install()
            assert not incident and world['observed'] and world['registered'] and d.menu_ready()
            assert d.journal['step']=='menu-ready'
            assert not (d.STATE/'lease.json').exists()
            if upgrade:
                assert json.loads(d.private_file(d.STATE/'takeover.json')) is False
            else:
                assert not (d.STATE/'takeover.json').exists()
            world['registered']=False
            assert d.original_ok()
            speaker['scalar']=.5
            assert not d.original_ok()
            sample.update(devices=[phones,speaker],microphone='new.input')
            atomic(d.STATE/'lease.json',dict(build=m['build'],approved=True))
            for key in ('dOut','sOut'):
                original=sample[key]
                sample[key]=VUID
                try:
                    removal.uninstall()
                    raise AssertionError('removed while virtual device selected')
                except RuntimeError as error:
                    assert '以外的任意输出' in str(error)
                sample[key]=original
            assert not d.BUILD.exists()
            keep=model==TARGETS[1]
            saved=d.STATE/'manifest.json'
            assert saved.read_bytes()==(package/'manifest.json').read_bytes()
            atomic(d.STATE/'controller.lock',b'')
            with removal.locked(d.STATE):
                try: removal.uninstall()
                except RuntimeError as busy: assert '操作正在进行' in str(busy)
                else: raise AssertionError('concurrent removal')
            def refuses(reason):
                try: removal.uninstall(keep)
                except RuntimeError as error:
                    assert reason in str(error),error
                else: raise AssertionError('unexpected removal')
                assert d.APP.is_dir() and d.LOGIN.exists() and d.STATE.is_dir()
            atomic(saved,{})
            refuses('卸载清单')
            saved.unlink()
            refuses('旧版缺少卸载清单')
            removal.load_manifest(record,package)
            receipt.write_text('0'*64)
            refuses('系统回执')
            receipt.write_text(record['receipt'])
            outsider=tmp/'unrelated'
            outsider.write_text('untouched')
            link=d.STATE/'takeover.json'
            link.unlink(missing_ok=True)
            link.symlink_to(outsider)
            refuses('无法确认文件归属')
            link.unlink()
            atomic(link,False)
            atomic(d.STATE/'state.json',dict(volumeScalar=.8,muted=True,pending=False,targetUID='private',strict=False))
            prefs=tmp/'Preferences'/(DAILY+'.plist')
            prefs.parent.mkdir()
            atomic(prefs,plistlib.dumps({'update.channel':'alpha','update.route':'direct','update.check':False,'foreign':'discard'}))
            support=d.STATE.parent
            old=support/('DellAudio.history-'+now())
            old.mkdir()
            atomic(old/'installation.json',record)
            unknown=support/('DellAudio.history-'+now())
            unknown.mkdir()
            (unknown/'do-not-delete').symlink_to(outsider)
            cache=tmp/'Caches'/DAILY/'Updates'
            cache.mkdir(parents=True)
            atomic(cache/'update.zip',b'update')
            staged=cache/'install-12345678-0000-1111-2222-333333333333/DellAudio Installer.app/Contents'
            (staged/'MacOS').mkdir(parents=True)
            atomic(staged/'MacOS/Installer',b'cached fixture')
            packages=support/'DellAudio Packages'
            (packages/'build/private').mkdir(parents=True)
            atomic(packages/'build/private/initial.json',sample)
            if upgrade:
                cached=packages/'build/local'/m['build']
                shutil.copytree(package,cached,ignore=shutil.ignore_patterns('checks.json'))
                atomic(cached/'manifest.json',dict(m,fixture=False))
            world.update(cancelRemoval=True)
            refuses('cancelRemoval')
            assert not (d.STATE/'removal.json').exists() and d.receipt() and old.exists() and prefs.exists()
            world.update(cancelRemoval=False,stale=True)
            refuses('系统组件已移除')
            assert (d.STATE/'removal.json').exists() and not d.receipt()
            world.update(visible=False,stale=False)
            publish=d.publish
            def interrupt(p,dest):
                if p==d.STATE: raise RuntimeError('interrupt')
                publish(p,dest)
            d.publish=interrupt
            refuses('interrupt')
            d.publish=publish
            left=removal.uninstall(keep)
            assert left==[str(unknown)],left
            assert outsider.read_text()=='untouched' and (unknown/'do-not-delete').is_symlink()
            assert not old.exists() and not cache.parent.exists() and not packages.exists()
            assert prefs.exists()==keep
            if keep:
                assert removal.read_settings()==dict(app=DAILY,automatic=False,scalar=.05,muted=True)
                assert plistlib.loads(prefs.read_bytes())=={'update.channel':'alpha','update.route':'direct','update.check':False}
            else: assert not removal.settings_path().exists()
        except RuntimeError as failure:
            if upgrade:
                assert incident and (d.STATE/'sentinel').read_bytes()==b'untouched',failure
                assert d.LOGIN.is_file() and d.APP.is_dir() and not world['registered']
                assert receipt.read_text()==sha(prior/'manifest.json')
                assert world['steps']==(['upgrade'] if incident=='cancel' else ['upgrade','rollback'])
                return
            assert incident and d.journal['step']=='restored',failure
            assert incident in ('bootstrap','ack','crash') or incident==str(failure)
        expected=['upgrade' if upgrade else 'install']
        if incident=='restart': expected.append('restart')
        if not incident: expected+=['retire','retire']
        elif incident!='cancel': expected.append('remove')
        assert world['steps']==expected and not d.receipt() and not world['visible']
        assert not d.STATE.exists() and len(list(d.STATE.parent.glob('DellAudio.history-*')))==1
        assert not world['registered'] and not d.LOGIN.exists() and not d.APP.exists()
        if not incident and keep:
            d.package=package
            d.journal={}
            sample['devices'].append(display)
            d.install()
            assert json.loads(d.private_file(d.STATE/'initial-level.json'))==dict(scalar=.05,muted=True)
            assert not json.loads(d.private_file(d.STATE/'takeover.json'))
            assert not any((d.STATE/f).exists() for f in ('state.json','lease.json','removal.json'))
            assert not removal.settings_path().exists()
            d.LOGIN.unlink()  # A previously disabled login may still have a loaded job.
            world.update(quit=True)
            unknown.rename(support/'DellAudio.history-not-an-app-backup')
            assert removal.uninstall()==[]
            assert (support/'DellAudio.history-not-an-app-backup/do-not-delete').is_symlink()
            assert not world['registered'] and not d.STATE.exists() and not d.APP.exists() and not prefs.exists()

for event in ['cancel','receipt','restart','route-restart','observe','bootstrap','ack','crash',None]:
    for model in TARGETS:
        exercise(event,model)
    exercise(event,TARGETS[0],upgrade=True)
print('PASS simulated upgrade and rollback of previous menu, login, receipt and state')
print('PASS package-free removal, legacy manifest, refusal of foreign data, safe preferences, cancellation, stale audio and user-commit retry without reauthorization')
print('PASS reinstallation with capped muted volume, fresh binding and no lease; removal with login disabled')
print('PASS both Dell models with wired headphones, simulated clean install, uninstall and rollback, cancelled prompt, restart, B0, bootstrap and wrong PID failures; no commands run')
