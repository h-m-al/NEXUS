"""Run from a verified fresh local Mac copy, never a checkout or CI."""
import argparse
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

from ios_simulator import frame_warnings, supported_xcode, ready_simulator, stop_process, StartupError, candidates, service_ready
from native_proof import require, CheckFailed, sha, extract, publish, verify_archive, DEMO, CONNECTED, SESSION_CASE, AUDIT_CASES, AUDIT_STAGES, ENFORCEMENT, ENFORCEMENT_CASE
from test_demo_interactions import TESTS, tablet, verify_cases
from verify_simulator import bundle_contents, BUNDLE_ID

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT/'build'
DD = BUILD/'DerivedData'
APP = DD/'Build/Products/Debug-iphonesimulator/NEXUS.app'
DIAGNOSTICS = BUILD/'QA.txt'
CURRENT = 'preflight'


def log(text):
    line = time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime())+' '+text
    print(line,flush=True)
    with DIAGNOSTICS.open('a',encoding='utf8') as output:
        print(line,file=output)


def command(stage, args, timeout, native=False):
    global CURRENT
    CURRENT = stage
    log(stage+' started')
    with tempfile.TemporaryFile(dir=BUILD) as stream:
        task = subprocess.Popen(args,cwd=ROOT,stdin=subprocess.DEVNULL,stdout=stream,
                                stderr=subprocess.STDOUT,start_new_session=True)
        try:
            code = task.wait(timeout=timeout)
        except BaseException:
            stop_process(task)
            raise
        stream.seek(0)
        data = stream.read().decode('utf8',errors='replace')
    # Never copy typed input, request bodies, UI trees, raw command lines or credentials.
    if native:
        for marker in re.findall(r'(?m)\bNEXUS_(?:STAGE|LOGIN) (?:ENFORCE|DENIAL|ELIGIBLE|SESSION|REPORT_LOGIN|ROOM|REPORT|RECEIPT|MODERATOR|UPLOAD|CLIP_REVIEW|VIEWER|SESSION_REQUEST|SESSION_CONFIRM|KEYBOARD_VISIBLE|KEYBOARD_HIDDEN)\b',data):
            log(marker)
        for marker in re.findall(r'(?m)\bNEXUS_STAGE AUDIT_([A-Z]+)\b',data):
            if marker in AUDIT_STAGES:
                log('NEXUS_STAGE AUDIT_'+marker)
        issues = re.findall(r'(?mi)\b(warning|error):',data.lower())
        for path,line,kind in re.findall(r'(?mi)([\w.-]+\.swift):(\d+)(?::\d+)?: (warning|error):',data)[-18:]:
            log(path+' line '+line+' '+kind)
        log(stage+' exit '+str(code)+' warnings '+str(issues.count('warning'))+' errors '+str(issues.count('error')))
        for op in re.findall(r'\b(XCTAssert\w* failed|XCTUnwrap failed|XCTFail|Failed to tap|Failed to type)\b',data)[-4:]:
            log(op)
        invalid = frame_warnings(data)
        if invalid:
            log(stage+' invalid frame diagnostics '+str(invalid))
        require(code==0 and not issues and not invalid,'Build or test needs review. Inspect the private result bundle locally.')
    require(code==0,stage+' failed')
    return data


def run_step(device, stage, connected, methods=()):
    result = BUILD/(stage+'.xcresult')
    require(not result.exists(),'Fresh result path required')
    args = ['xcodebuild','test' if methods else 'build','-project','NEXUS.xcodeproj','-scheme','NEXUS',
            '-configuration','Debug','-destination','platform=iOS Simulator,id='+device+',arch=arm64',
            '-derivedDataPath',str(DD),'-resultBundlePath',str(result),'-parallel-testing-enabled','NO',
            '-skipPackageUpdates','-disableAutomaticPackageResolution',
            'NEXUS_ALLOW_LOCAL_EMULATORS='+('YES' if connected else 'NO'),'ARCHS=arm64','ONLY_ACTIVE_ARCH=NO',
            'NEXUS_FIREBASE_PROJECT_ID=','NEXUS_FIREBASE_WEB_API_KEY=','NEXUS_FIREBASE_DATABASE_URL=',
            'NEXUS_CLOUDINARY_CLOUD=','NEXUS_HIGHLIGHT_MEDIA_URL=']
    auditing = bool(set(methods).intersection(AUDIT_CASES))
    if auditing:
        require(not connected and tuple(methods)==AUDIT_CASES,'Audits require an isolated offline target')
        args += ['SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG NEXUS_LOCAL_QA NEXUS_AUDIT_QA']
    if connected and methods:
        # Only the UI-test source uses NEXUS_CONNECTED_QA. The app has no test login or data hooks.
        args += ['SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DEBUG NEXUS_LOCAL_QA NEXUS_CONNECTED_QA']
    if ENFORCEMENT_CASE in methods:
        require(connected and tuple(methods)==(ENFORCEMENT_CASE,),'Expected a separate local enforcement test')
        args[-1] += ' NEXUS_ENFORCEMENT_QA'
    if methods and (connected or auditing or len(methods)==1):
        args += ['-only-testing:'+name for name in methods]
    command(stage,args,1200,native=True)
    require(result.is_dir(),'No result bundle for '+stage)
    if methods:
        def read(kind):
            return json.loads(command('read '+kind,['xcrun','xcresulttool','get','test-results',kind,
                                                     '--path',str(result)],110))
        try:
            executed = verify_cases(read('summary'),read('tests'),methods)
        except (ValueError,KeyError):
            raise CheckFailed('Unexpected, skipped, duplicate or failed native tests') from None
        log('Passed exactly once '+', '.join(executed))
    return result


def inspect_app(connected):
    expected = bundle_contents(APP,hosted=not connected)
    binary = str(APP/'NEXUS')
    require('arm64' in command('architecture',['xcrun','lipo','-archs',binary],25).split(),'No arm64 simulator slice')
    require(re.search(r'^\s*platform\s+IOSSIMULATOR\s*$',command('Mach-O',['xcrun','vtool','-show-build',binary],30),re.M),
            'Invalid simulator platform')
    info = plistlib.loads((APP/'Info.plist').read_bytes())
    require(info.get('NexusAllowLocalEmulators')==('YES' if connected else 'NO'),'Unexpected service mode')
    require(not any(info.get(name) for name in ('NexusFirebaseWebAPIKey','NexusFirebaseProjectID',
             'NexusFirebaseDatabaseURL','NexusCloudinaryCloud','NexusHighlightMediaURL')),'Hosted service configuration detected')
    for path in APP.rglob('*'):
        require(path.name not in ('GoogleService-Info.plist','demo-accounts.json','PrivateRehearsalInput.swift')
                and '.xctest' not in path.name,'Unsafe app contents')
        if path.is_file() and path.suffix in ('.mp4','.jpg','.html','.svg'):
            source = list((ROOT/'NEXUS').rglob(path.name))
            if source:
                require(len(source)==1 and sha(source[0].read_bytes())==sha(path.read_bytes()),'Changed embedded resource')
    for file in (ROOT/'NEXUS/Features/Discovery/Views').glob('nexus-voice-*.svg'):
        require((APP/file.name).is_file() and (APP/file.name).read_bytes()==file.read_bytes(),
                'Missing or changed room symbol')
    manifest=plistlib.loads((APP/'PrivacyInfo.xcprivacy').read_bytes())
    require(manifest.get('NSPrivacyTracking') is False,'Unexpected tracking')
    require(any(row.get('NSPrivacyAccessedAPIType')=='NSPrivacyAccessedAPICategoryFileTimestamp'
                and 'C617.1' in row.get('NSPrivacyAccessedAPITypeReasons',[])
                for row in manifest.get('NSPrivacyAccessedAPITypes',[])), 'Missing timestamp declaration')
    require(len(expected)>10,'Missing bundle resources')
    log('Verified simulator architecture, service mode, resources and privacy configuration')
    return expected


def package_demo(tag):
    inspect_app(False)
    archive = BUILD/('NEXUS-Simulator-demo-arm64-'+tag+'.zip')
    require(not archive.exists(), 'No archive overwrite')
    with tempfile.TemporaryDirectory(prefix='package-',dir=BUILD) as folder:
        candidate = Path(folder)/'candidate.zip'
        command('archive offline simulator',['ditto','-c','-k','--norsrc','--keepParent',str(APP),str(candidate)],180)
        verify_archive(APP,candidate,'NEXUS')
        require(not archive.exists() and not archive.is_symlink(),'Refusing to replace an existing archive')
        candidate.rename(archive)
    log('Verified offline simulator ZIP SHA-256 '+sha(archive.read_bytes()))


def metadata(kind, tag, family, runtime, xcode, tests):
    return {'mode':kind,'finished_utc':time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime()),'source':tag,'device':family,'runtime':runtime,'xcode':xcode,
            'analytics':'excluded in this offline QA target','methods':list(tests)}


def accessibility(device, family, runtime, tag, xcode):
    run_step(device,family+'-build',False)
    inspect_app(False)
    methods = AUDIT_CASES
    bundle = run_step(device,family+'-accessibility',False,methods)
    inspect_app(False)
    # Check that the two F08 cases actually yielded their expected native captures.
    # Leave all originals in the private result bundle.
    review_images = ('f08-reports-all','f08-verify-all','f08-short-reason','f08-confirmation',
                     'f08-decision-recorded','f08-pending-receipt','f08-player-history','f08-player-decision')
    extract(bundle,review_images,command)
    record = metadata('accessibility',tag,family,runtime,xcode,methods)
    record['verifiedF08Attachments'] = list(review_images)
    record['result_bundle'] = bundle.name
    record['auditedStages'] = list(AUDIT_STAGES)
    return {},record


def demo(device, family, runtime, tag, xcode):
    run_step(device,family+'-build',False)
    inspect_app(False)
    repetitions = 2 if family=='phone' else 1
    names = []
    for turn in range(1,repetitions+1):
        result = run_step(device,family+'-all-'+str(turn),False,TESTS)
        names.extend(TESTS)
    originals = extract(result,DEMO,command)
    if family=='phone':
        for index,method in enumerate(TESTS + TESTS[::-1],start=1):
            run_step(device,'phone-isolated-'+str(index),False,(method,))
            names.append(method)
    return originals,metadata('demo',tag,family,runtime,xcode,names)


def enforcement(device,family,runtime,tag,xcode):
    return connected(device,family,runtime,tag,xcode,enforcing=True)


def connected(device,family,runtime,tag,xcode,enforcing=False):
    phases = ENFORCEMENT if enforcing else CONNECTED
    from local_services import services
    run_step(device,family+'-build',True)
    inspect_app(True)
    screens,checks = {},{}
    with services() as server:
        server.check('prepare')
        log('Verified five isolated accounts, coach schedules, clean queues and teammate presence')
        run_step(device,family+'-session',True,(SESSION_CASE,))
        server.healthy()
        log('Passed session restoration, identity and sign-out checks')
        # Import the verified read-only calendar helper from the extracted root.
        # It signs in with the real disposable identities, never writes a booking.
        sys.path.insert(1,str(ROOT))
        from booking_rehearsal import Rehearsal
        calendar = None
        request = None
        report_id = None
        for phase,method,names,key in phases:
            server.healthy()
            if phase=='requested':
                calendar = Rehearsal.open()
            result = run_step(device,family+'-'+phase,True,(method,))
            if phase in ('requested','confirmed'):
                require(calendar is not None, 'Calendar was not initially verified')
                request = calendar.native_receipt(phase,request)
                identifier = request['name'].split('/')[-1]
                values = request['fields']
                check = dict(status=values['status']['stringValue'], hourlyFils=int(values['hourlyFils']['integerValue']),
                             totalFils=int(values['priceFils']['integerValue']), minutes=int(values['minutes']['integerValue']),
                             bothCalendars=True,unrelatedRead=403,noMessageSent=True)
                server.healthy()
            else:
                check = server.check(phase)
                identifier = check.pop('id')
            if phase=='report':
                require(check['status']=='pending' and check['suspensionApplied'] is False,
                        'Original proposal must not have been enforced')
                report_id = identifier
            if phase=='enforced':
                require(enforcing and report_id and identifier==report_id and check=={
                    'status':'suspended','sameModeratorRecord':True,'days':7,'privateNotice':True,
                    'reportDenied':403,'noticeDenied':403,'onlyOtherPlayerPresent':True
                },'Enforcement must match the same previously pending report')
            if phase=='pending':
                submitted = identifier
            if phase=='approved':
                require(submitted==identifier,'The approved clip differs from the submission')
            screens.update(extract(result,names,command,key,identifier))
            checks[phase] = check
            log('Verified native and service correlation for '+phase)
    inspect_app(True)
    data = metadata('enforcement' if enforcing else 'connected',tag,family,runtime,xcode,[SESSION_CASE]+[row[1] for row in phases])
    data['emulators'] = checks
    data['session'] = 'Real Keychain restore, identity match, logout and second relaunch on a fresh simulator'
    data['loungePeer'] = 'Authenticated teammate joined via the local database API'
    if enforcing:
        data['scope'] = 'A separate seven-day restriction applied to a disposable emulator player only'
    else:
        data['video'] = 'Bundled MP4 selected through the real uploader and independently read by player B'
    return screens,data



def live_checks(server):
    """Data checks are read-only. VERIFY and RESET require a separate, explicit test-mail action."""
    from practice_mail import open_letter
    print('Keep this terminal open and all local account information private.',flush=True)
    confirmed = {}
    labels = {'report':'Reporter and moderator read the same pending case. Teammate denied. Both members present and no penalty.',
              'appeal':'Player and staff saw the same warning appeal. Independent decision verified. Reporter and audit privacy passed.',
              'pending':'Pending upload. Player B denied metadata and video (403).',
              'approved':'Same clip after approval. Player B read metadata and the original video (200).'}
    while True:
        step = input('REPORT / PENDING / APPROVED / APPEAL / VERIFY / RESET / END > ').strip().lower()
        if step=='end':
            log('Live session closed. Verified service checkpoints '+(', '.join(confirmed) or 'none'))
            print('This was an operator-led session. No automatic screenshots or native test results were created.')
            return
        if step in ('verify','reset'):
            try:
                if open_letter(server,step):
                    log('Accepted a disposable Auth emulator action / '+step)
                    print('Check verification in the app.' if step=='verify' else 'Sign in again in the app with the new test password.')
            except CheckFailed as error:
                print(str(error))
            continue
        if step not in labels:
            print('Only the named checkpoints are available.')
            continue
        if step in confirmed:
            print('Already checked earlier in this session. No new result recorded.')
            continue
        if step=='appeal' and 'report' not in confirmed:
            print('Verify the original private pending report before resolving the appeal.')
            continue
        if step=='approved' and 'pending' not in confirmed:
            print('Verify denial while the submission is pending, before approving it.')
            continue
        server.healthy()
        try:
            result = server.check(step)
        except CheckFailed:
            log('Live checkpoint incomplete '+step)
            print('Review the matching app action and exact sample text. No success recorded. Retry before continuing.')
            continue
        if step=='approved':
            before = confirmed['pending']
            require(all(result[k]==before[k] for k in ('id','sha256','bytes')),'Changed clip during review')
        if step=='appeal':
            require(confirmed['report']['id']==result['id'] and result['outcome'] in ('upheld','withdrawn'),
                    'Changed report during warning review')
            log('Verified warning outcome / '+result['outcome'])
        confirmed[step]=result
        log('Verified live service check '+step+' / '+labels[step])
        if step in ('pending','approved'):
            log('Original MP4 '+str(result['bytes'])+' bytes / SHA-256 '+result['sha256'])


def manual(phone,pad,operation):
    coaching = operation == 'coaching'
    guide = 'booking_rehearsal.py' if coaching else 'connected_rehearsal.py'
    from local_services import services
    require(sys.stdin.isatty(),'A private interactive terminal is required')
    run_step(phone,'manual-build',True)
    inspect_app(True)
    with services() as server:
        server.healthy()
        command('validate starting state',[sys.executable,'-B',guide,'--check-fixtures'],60)
        if operation=='live':
            server.check('prepare-live')
        for label,device in [('phone',phone),('tablet',pad)]:
            command(label+' install',['xcrun','simctl','install',device,str(APP)],90)
            command(label+' launch',['xcrun','simctl','launch',device,BUNDLE_ID],60)
        command('show local simulators',['open','-a','Simulator'],30)
        print('Use the private backend/.runtime/demo-accounts.json in this QA folder only.',flush=True)
        log('Started operator-led rehearsal. Keep logins and all simulator windows private.')
        if operation=='live':
            live_checks(server)
            server.healthy()
            return
        code = subprocess.call([sys.executable,'-B',guide],cwd=ROOT)
        require(code==0,'Operator-led rehearsal incomplete')
        server.healthy()
        if coaching:
            log('Verified booking, proposal, practice plan, private message and outsider checks.')
        else:
            log('Verified the two-account operator checkpoints. Physical audibility needs a separate observation.')


def source_unchanged(inputs):
    for name,digest in inputs.items():
        path = ROOT/name
        require(path.is_file() and not path.is_symlink() and sha(path.read_bytes()) == digest,
                'A verified input changed during testing')
    require(not any((ROOT/name).exists() for name in ('Configuration/Local.xcconfig', 'Configuration/Hosted.xcconfig',
                                                     'NEXUSUITests/PrivateRehearsalInput.swift')),
            'Unexpected configuration or fixture')


def host_inventory(sdk_text, runtimes, devices, family):
    """Validate the first choice using the same runtime rules as the test runner."""
    require(re.fullmatch(r'\d+\.\d+(?:\.\d+)?',sdk_text),'Cannot read the installed iOS Simulator SDK')
    runtime, phone = candidates(runtimes,devices,tuple(map(int,sdk_text.split('.'))),classroom=True)[0]
    info=next(item for item in runtimes if item.get('identifier')==runtime)
    supported={item.get('identifier') for item in info.get('supportedDeviceTypes') or []}
    installed={item.get('deviceTypeIdentifier') for item in devices.get(runtime,[]) if item.get('isAvailable')}
    pads={item for item in (supported or installed) if (item or '').startswith('com.apple.CoreSimulator.SimDeviceType.iPad-')}
    require(pads or family=='phone','An iPad device type is missing from the selected iOS runtime')
    return runtime,phone,len(pads)


def check_host(family):
    require(all(shutil.which(t) for t in ('xcrun','xcodebuild','ditto','open')),
            'Missing an Apple command. Check the active Xcode developer directory.')
    sdk = command('simulator SDK',['xcrun','--sdk','iphonesimulator','--show-sdk-version'],30).strip()
    runtimes,devices = service_ready(ROOT,time.monotonic()+225,'inventory')
    runtime,phone,pads = host_inventory(sdk,runtimes,devices,family)
    log('Simulator SDK '+sdk+' / first choice '+runtime+' / '+phone+' / iPad types '+str(pads))
    log('Prerequisites checked. No simulator created, build attempted, emulator started or test run.')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('operation',choices=('demo','accessibility','connected','enforcement','manual','coaching','live'))
    parser.add_argument('--device',choices=('phone','tablet','both'),default='both')
    parser.add_argument('--check-host',action='store_true')
    args = parser.parse_args()
    require(sys.platform=='darwin' and platform.machine()=='arm64' and not os.getenv('CI')
            and not os.getenv('GITHUB_ACTIONS'),'Requires a local Apple silicon Mac')
    require(os.getenv('NEXUS_LOCAL_RUN') == ROOT.name and not BUILD.exists(),'Start with python3 -B review_mac.py in a fresh review copy')
    os.umask(0o077)
    BUILD.mkdir(mode=0o700)
    os.environ['NEXUS_S3_DIAGNOSTICS']=str(DIAGNOSTICS)
    info = json.loads((ROOT/'LOCAL-QA.json').read_text())
    tag = info['source']
    require(re.fullmatch('[a-f0-9]{12}',tag) and info['mode']==('demo' if args.operation in ('demo','accessibility') else 'connected'),
            'Unexpected source or mode')
    log('Verified review inputs '+tag+' manifest '+info['manifest']+' variant '+info['project'])
    source_unchanged(info['files'])
    xcode = command('Xcode version',['xcodebuild','-version'],40).strip()
    require(supported_xcode(xcode),'Select Xcode 26.6 or 27 in Settings > Locations')
    log(xcode.replace('\n',' '))
    if args.operation not in ('demo','accessibility'):
        from local_services import prerequisites
        prerequisites()
    if args.check_host:
        check_host(args.device)
        source_unchanged(info['files'])
        return
    operation = enforcement if args.operation=='enforcement' else accessibility if args.operation=='accessibility' else connected if args.operation=='connected' else demo
    results = {}
    with ready_simulator(ROOT,DD,classroom=True) as (phone,runtime,model):
        if args.operation in ('manual','coaching','live'):
            with tablet(runtime,DD) as pad:
                manual(phone,pad,args.operation)
        elif args.device in ('phone','both'):
            results['phone'] = operation(phone,'phone',runtime,tag,xcode)
            results['phone'][1]['model'] = model
    if args.operation not in ('manual','coaching','live') and args.device in ('tablet','both'):
        with tablet(runtime,DD) as pad:
            command('dark tablet appearance',['xcrun','simctl','ui',pad,'appearance','dark'],30)
            results['tablet'] = operation(pad,'tablet',runtime,tag,xcode)
            results['tablet'][1]['requestedAppearance']='dark'
    source_unchanged(info['files'])
    for family,(screens,metadata_) in results.items():
        metadata_.update(manifest=info['manifest'],project=info['project'])
        if args.operation=='accessibility':
            require(not screens and metadata_['methods']==list(AUDIT_CASES), 'Invalid audit result')
            with (BUILD/('Audit-'+family+'.json')).open('x',encoding='utf8') as receipt:
                json.dump(metadata_,receipt,sort_keys=True,indent=2)
            log('Completed the fifteen accessibility audits on '+family)
            continue
        publish(BUILD/('Screens-'+family),screens,metadata_)
        log('Verified '+str(len(screens))+' original PNGs for '+family)
    if args.operation=='demo' and set(results)=={'phone','tablet'}:
        package_demo(tag)
    log('Finished '+args.operation+' for '+tag+' on this Mac')


if __name__=='__main__':
    try:
        main()
    except (Exception,KeyboardInterrupt) as problem:
        safe = str(problem) if isinstance(problem,(CheckFailed,StartupError)) else type(problem).__name__
        if DIAGNOSTICS.is_file():
            log('Stopped during '+CURRENT+' / '+safe)
        sys.exit('Private rehearsal stopped. '+safe)
    finally:
        # Only inside the newly extracted local run. Xcode's DerivedData contains
        # a compiled UI-test runner with disposable logins. It is never exported.
        if (os.environ.get('NEXUS_LOCAL_RUN')==ROOT.name and ROOT.name.startswith('QA-')
                and DD.is_dir() and not DD.is_symlink() and DD.resolve()==ROOT/'build/DerivedData'):
            shutil.rmtree(DD)
