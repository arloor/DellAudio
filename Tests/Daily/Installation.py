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
d.capture=d.processes=d.run=d.inventory=d.loaded=d.control=d.observe=d.installed=reject
admin.authorize=reject

def exercise(incident,standalone,upgrade=False):
    global tmp
    with tempfile.TemporaryDirectory(dir=BUILD/'tests') as folder,contextlib.redirect_stdout(io.StringIO()):
        tmp=Path(folder)
        d.package=package
        d.manifest=m
        d.STATE=tmp/'state'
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
        d.ACTION_LOG=d.STATE/'log'
        d.journal={'active':False}
        sample=dict(dOut='EQMOutputCapture',sOut='fixture.display',microphone='fixture.input',
                    eqMac=[dict(pid=456,state='S')],legacyFiles={str(k):'f'*64 for k in (EQ,ROLD,RESTORE)},
                    devices=[
                        dict(name=TARGET,uid='fixture.display',transport=DPORT,alive=True,streams=1,
                             channels=2,hz=48000,inputs=0),
                        dict(name=EQ_OUTPUT,uid='EQMOutputCapture',scalar=.35,muted=False,alive=True,streams=1),
                        dict(name='builtin',uid='fixture.builtin',transport=BUILTIN,scalar=0,muted=True,
                             alive=True,streams=1)])
        sample.update(console=os.getuid(), user=os.getuid(), agentLoaded=False, restoreLoaded=False, restore=[])
        sample['legacyFiles']={str(EQ):'f'*64}
        if standalone:
            sample.update(dOut='fixture.display',eqMac=[],legacyFiles={})
            sample['devices'].pop(1)
        environment(sample)
        for change in (dict(dOut='fixture.builtin'),dict(sOut='fixture.input'),
                       dict(agentLoaded=True),dict(restoreLoaded=True)):
            try:
                environment(dict(sample,**change))
                raise AssertionError('unexpected enrollment')
            except RuntimeError:
                pass
        record=d.baseline_record(sample)
        assert record['directBaseline']==standalone and (record['eqSHA'] is None)==standalone
        assert record['helperSHA'] is None and record['plistSHA'] is None
        atomic(d.PRIVATE/'initial.json',sample)
        world=dict(registered=False,observed=False,visible=False,steps=[])
        d.virtual_present=lambda:world['visible']
        d.environment=environment
        d.snapshot=lambda p:copy.deepcopy(sample)
        d.preflight=lambda p,save:copy.deepcopy(sample)
        d.inventory=lambda:copy.deepcopy(sample)
        d.until=lambda f,t=10:f()
        d.processes=lambda path: [dict(pid=123,state='S')] if path==d.EXECUTABLE and world['registered'] else []
        d.loaded=lambda l,domain=GUI: ((l==DAILY and world['registered']) or l==LEGACY or
                                       (l==BROKER and domain=='system' and d.PLIST.exists()))
        receipt=d.HELP/'receipt'
        d.receipt=lambda:receipt.is_file() and receipt.read_text()==sha(package/'manifest.json')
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
            assert new==package
            world['steps'].append(action)
            if action=='install':
                assert d.original_ok() and not d.PLIST.exists()
                if incident=='cancel': raise RuntimeError('cancel')
                d.HELP.mkdir()
                d.DRV.mkdir()
                d.PLIST.touch()
                receipt.write_text(sha(package/'manifest.json'))
                world['visible']=incident!='restart'
            elif action=='remove':
                assert d.receipt()
                receipt.unlink()
                d.HELP.rmdir()
                d.DRV.rmdir()
                d.PLIST.unlink()
                world['visible']=False
            elif action=='restart':
                assert incident=='restart'
                raise RuntimeError('restart')
            else: reject(action)
        d.admin.authorize=change
        def recover():
            if d.receipt() and incident=='eq-restart': raise RuntimeError('eq-restart')
        d.recover_after_restart=recover
        def observe():
            assert not d.LOGIN.exists() and not d.APP.exists()
            assert not d.processes(d.AGENT) and d.receipt()
            if incident=='observe': raise RuntimeError('observe')
            world['observed']=True
        d.observe=observe
        def call(exe,action,*rest,**opts):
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
            atomic(d.STATE/'sentinel',b'untouched')
            d.copy_app()
        try:
            if upgrade:
                u.replace(prior,sample)
            else:
                d.install()
            assert not incident and world['observed'] and world['registered'] and d.menu_ready()
            assert d.journal['step']=='menu-ready'
            assert not (d.STATE/'lease.json').exists()
            world['registered']=False  # User quit after handing control back.
            d.uninstall()
            assert d.journal['step']=='removed'
        except RuntimeError as failure:
            if upgrade:
                assert incident and (d.STATE/'sentinel').read_bytes()==b'untouched',failure
                assert d.LOGIN.is_file() and d.APP.is_dir() and not world['registered']
                assert receipt.read_text()==sha(prior/'manifest.json')
                assert world['steps']==(['upgrade'] if incident=='cancel' else ['upgrade','rollback'])
                return
            assert incident and d.journal['step']=='restored',failure
            assert incident in ('bootstrap','ack') or incident==str(failure)
        expected=['upgrade' if upgrade else 'install']
        if incident=='restart': expected.append('restart')
        if incident!='cancel': expected.append('remove')
        assert world['steps']==expected and not d.receipt() and not world['visible']
        assert not d.STATE.exists() and len(list(tmp.glob('DellAudio.history-*')))==(2 if upgrade else 1)
        assert not world['registered'] and not d.LOGIN.exists() and not d.APP.exists()

for event in ['cancel','receipt','restart','eq-restart','observe','bootstrap','ack',None]:
    exercise(event,True)
    exercise(event,False)
    exercise(event,False,upgrade=True)
print('PASS simulated upgrade and rollback of previous menu, login, receipt and state')
print('PASS standalone and eqMac without helper, simulated clean install, uninstall and rollback, cancelled prompt, restart, B0, bootstrap and wrong PID failures; no commands run')
