"""Build a private simulator application from the verified NEXUS handover manifest.
No install, automatic login, deployment, test account creation or Firebase writes.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import subprocess as sp
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
SOURCE = ROOT
MANIFEST = 'ca76890c9df86535d027ba7c3c4ff2d355f9ce971a70b79c65bcfc6e90776ca3'
PROJECT = 'c30240eb44ae490e6ae844a6c2d6cccf9915638cc8d440645b36c8a665a89de3'
FIELDS = {
    'NEXUS_ALLOW_LOCAL_EMULATORS': 'NexusAllowLocalEmulators',
    'NEXUS_FIREBASE_PROJECT_ID': 'NexusFirebaseProjectID',
    'NEXUS_FIREBASE_WEB_API_KEY': 'NexusFirebaseWebAPIKey',
    'NEXUS_FIREBASE_DATABASE_URL': 'NexusFirebaseDatabaseURL',
    'NEXUS_HIGHLIGHT_MEDIA_URL': 'NexusHighlightMediaURL',
    'NEXUS_CLOUDINARY_CLOUD': 'NexusCloudinaryCloud',
}


def need(condition, text):
    if not condition:
        raise ValueError(text)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def checked_manifest():
    data = (SOURCE/'scripts/qa-inputs.json').read_bytes()
    need(digest(data) == MANIFEST, 'Wrong manifest. Extract a new copy.')
    listed = json.loads(data)
    need(len(listed) == 343, 'Wrong input count.')
    for name, fingerprint in listed.items():
        item = SOURCE/name
        need(item.resolve() == item and item.is_file() and digest(item.read_bytes()) == fingerprint,
             'Missing or changed input. Extract a fresh copy.')
    return listed


def inputs():
    checked_manifest()
    need(not any((SOURCE/name).exists() for name in ('Configuration/Hosted.xcconfig','Configuration/Local.xcconfig',
          'NEXUS/GoogleService-Info.plist', 'GoogleService-Info.plist')), 'Keep client settings outside the project.')
    sys.path.insert(0, str(SOURCE))
    import mac_full_build as full
    files = full.inputs()
    from prepare_cloud import layout
    layout(files)
    return full, files


def config(path):
    need(path.is_absolute() and path.name == 'Hosted.xcconfig' and path.is_file()
         and not path.is_symlink() and path.resolve() == path and not path.resolve().is_relative_to(ROOT),
         'Use the external Hosted.xcconfig file.')
    if os.name == 'posix':
        for p in (path, path.parent):
            need(p.stat().st_uid == os.getuid() and p.stat().st_mode & 0o077 == 0,
                 'Use your own local private folder, mode 700, and config file, mode 600.')
    return parse_overlay(path.read_text(encoding='utf-8-sig'))


def parse_overlay(text):
    lines = text.splitlines()
    need(len(lines) == len(FIELDS) and all(' = ' in line for line in lines), 'Unexpected config format.')
    values = dict(line.split(' = ', 1) for line in lines)
    need(set(values) == set(FIELDS), 'Unexpected settings.')
    project = values['NEXUS_FIREBASE_PROJECT_ID']
    need(digest(project.encode()) == PROJECT, 'Wrong Firebase project.')
    need(values['NEXUS_ALLOW_LOCAL_EMULATORS'] == 'NO' and
         re.fullmatch(r'AIza[A-Za-z0-9_-]{35}',values['NEXUS_FIREBASE_WEB_API_KEY']) and
         values['NEXUS_FIREBASE_DATABASE_URL'] in
         ['https:/$()/'+project+'-default-rtdb.europe-west1.firebasedatabase.app'+end for end in ('','/')] and
         not values['NEXUS_HIGHLIGHT_MEDIA_URL'] and not values['NEXUS_CLOUDINARY_CLOUD'],
         'Unexpected original overlay. Stop and check the original on the ASUS.')
    return values


def analytics_client(path, expected, project_bytes):
    """Read only the client metadata used by this app, with no network access."""
    from scripts.configure_hosted_simulator import apple_settings
    need(path.is_absolute() and path.name == 'GoogleService-Info.plist'
         and path.is_file() and not path.is_symlink() and path.resolve() == path
         and not path.is_relative_to(ROOT) and path.stat().st_size <= 65536,
         'Keep the registered Apple client plist outside the project.')
    if os.name == 'posix':
        for entry in (path, path.parent):
            need(entry.stat().st_uid == os.getuid() and entry.stat().st_mode & 0o077 == 0,
                 'Use owner-only permissions for the Apple client and its folder.')
    raw = path.read_bytes()
    try:
        supplied = apple_settings(raw, project_bytes.decode('utf-8'))
        client = plistlib.loads(raw)
    except Exception:
        raise ValueError('Invalid Apple client. Check the app registration privately.') from None
    need(supplied == expected and expected['NEXUS_ALLOW_LOCAL_EMULATORS'] == 'NO',
         'The Apple client and private hosted settings do not match.')
    # A local flag is a precaution, never proof that Analytics is linked or receiving events.
    need(client.get('IS_ANALYTICS_ENABLED') is True,
         'No positive Analytics flag in this Apple file. Verify the project integration before a private trial.')
    names = ('PLIST_VERSION','BUNDLE_ID','GOOGLE_APP_ID','PROJECT_ID','GCM_SENDER_ID',
             'API_KEY','DATABASE_URL','IS_ANALYTICS_ENABLED')
    return plistlib.dumps({name:client[name] for name in names})


def verify_analytics_product(app, info, client):
    found = list(app.rglob('GoogleService-Info.plist'))
    if client is None:
        need(not found, 'Unexpected bundled client plist.')
        need(all(info.get(key) is False for key in ('FIREBASE_ANALYTICS_COLLECTION_ENABLED',
             'FirebaseAutomaticScreenReportingEnabled','GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED',
             'GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS')),
             'Keep Analytics collection disabled.')
        return
    need(found == [app/'GoogleService-Info.plist'] and not found[0].is_symlink()
         and plistlib.loads(found[0].read_bytes()) == plistlib.loads(client),
         'Check the private Analytics product. Do not install.')
    need(all(info.get(key) is False for key in ('FIREBASE_ANALYTICS_COLLECTION_ENABLED',
         'FirebaseAutomaticScreenReportingEnabled','GOOGLE_ANALYTICS_IDFV_COLLECTION_ENABLED',
         'GOOGLE_ANALYTICS_DEFAULT_ALLOW_AD_PERSONALIZATION_SIGNALS')),
         'Analytics opt-in defaults changed. Do not install.')


def product(app, expected, full, client=None):
    full.inspect_product(app)
    full.bundle_contents(app, hosted=bool(expected['NEXUS_FIREBASE_PROJECT_ID']))
    info = plistlib.loads((app/'Info.plist').read_bytes())
    for key, field in FIELDS.items():
        need(info.get(field, '') == expected[key].replace('$()', ''), 'Built configuration mismatch. Do not install.')
    need(info.get('NexusApprovedMediaURL', '') == expected['NEXUS_HIGHLIGHT_MEDIA_URL'].replace('$()', ''),
         'Built gateway pin mismatch. Do not install.')
    verify_analytics_product(app, info, client)
    binary = str(app/'NEXUS')
    for tool, arg, pattern in [('lipo','-archs',r'\barm64\b'),
                               ('vtool','-show-build',r'(?m)^\s*platform\s+IOSSIMULATOR\s*$')]:
        out = sp.check_output(['xcrun',tool,arg,binary],stderr=sp.DEVNULL,timeout=60,text=True)
        need(re.search(pattern,out), 'Check the binary platform or architecture.')


def simulator_command(full, files, mode, derived):
    need(mode in ('hosted', 'analytics', 'offline'), 'Unknown build mode.')
    command = full.command('Debug', derived)
    need(command[:5] == ['xcodebuild', '-project', 'NEXUS.xcodeproj', '-scheme', 'NEXUS'],
         'Unexpected build driver.')
    if mode == 'offline':
        demo = files['NEXUS-Class.xcodeproj/project.pbxproj']
        need(demo.count(b'NEXUS_LOCAL_QA') == 2 and
             demo.count(b'NEXUS_ALLOW_LOCAL_EMULATORS = EXPLICIT;') == 2, 'Invalid demo project.')
        command[2] = 'NEXUS-Class.xcodeproj'
    return command


def build(full, files, mode, path, expected, client=None):
    need((mode == 'offline') == (path is None), 'Use an overlay only with private builds.')
    need((mode == 'analytics') == (client is not None), 'Use the separate private Analytics mode.')
    need(sys.platform == 'darwin' and platform.machine() == 'arm64', 'Use a native Apple silicon Mac terminal.')
    need(not any(k in os.environ for k in ['CI','GITHUB_ACTIONS','XCODE_XCCONFIG_FILE','NEXUS_APPROVED_MEDIA_URL',
                                           'NEXUS_CLASSROOM_EMULATOR',*FIELDS]),
         'Use a clean interactive Terminal without CI or setting overrides.')
    version = sp.check_output(['xcodebuild','-version'],timeout=40,text=True)
    from scripts.ios_simulator import supported_xcode
    need(supported_xcode(version), 'Select Xcode 26.6 or 27 in Settings > Locations.')
    os.umask(0o077)
    directory = Path(tempfile.mkdtemp(prefix='NEXUS-'+mode+'-'+MANIFEST[:12]+'-', dir=Path.home()))
    print('Keep this build folder private:', directory,flush=True)
    project, derived = directory/'Project', directory/'DerivedData'
    for name, data in files.items():
        item = project/name
        item.parent.mkdir(parents=True, exist_ok=True)
        item.write_bytes(data)
    command = simulator_command(full, files, mode, derived)
    need(command.pop() == 'build','Unexpected build driver.')
    if path:
        command.extend(['-xcconfig',str(path)])
    else:
        command.extend([key+'='+value for key,value in expected.items()])
    command.extend(['ARCHS=arm64','ONLY_ACTIVE_ARCH=NO','build'])
    # Xcode can echo resolved settings. Keep raw output in a mode-600 log.
    log = directory/'private-build.log'
    temporary_client = project/'NEXUS/GoogleService-Info.plist'
    if client is not None:
        with temporary_client.open('xb') as out:
            out.write(client)
    try:
        with log.open('xb') as output:
            status = sp.run(command,cwd=project,stdout=output,stderr=sp.STDOUT,timeout=2400).returncode
    finally:
        if client is not None:
            temporary_client.unlink(missing_ok=True)
    result = full.check_log(log,status)
    print('Build exit',status,'warnings',result['warning_lines'],'errors',result['error_lines'])
    need(result['clean'], 'Review the private build log locally. No clean build recorded.')
    need(all((project/name).read_bytes()==data for name,data in files.items()), 'Build inputs changed.')
    app = derived/'Build/Products/Debug-iphonesimulator/NEXUS.app'
    product(app,expected,full,client)
    print('Verified',mode,'simulator product. No UI execution or sign-in performed.')
    print('Drag this app onto each new dedicated simulator:',app)
    sp.run(['open','-R',str(app)],check=True,timeout=30)


def installed_product(device):
    """Read a simulator's installed app, with no launch, login, build or network."""
    need(sys.platform == 'darwin' and platform.machine() == 'arm64', 'Use a native Apple silicon Terminal.')
    need(device == 'booted' or re.fullmatch(r'[A-Fa-f0-9]{8}(?:-[A-Fa-f0-9]{4}){3}-[A-Fa-f0-9]{12}', device),
         'Provide one booted simulator UDID.')
    listed = checked_manifest()
    import mac_full_build as full
    from prepare_cloud import settings
    path = SOURCE/'Configuration'/'Hosted.xcconfig'
    need(path.resolve() == path and path.is_file() and path.stat().st_uid == os.getuid()
         and path.stat().st_size < 4096, 'Check your direct Configuration/Hosted.xcconfig copy.')
    original = parse_overlay(path.read_text(encoding='utf-8-sig'))
    files = {key: (SOURCE/key).read_bytes() for key in listed if key.endswith(('media-origin.json', '.xcconfig'))}
    expected = settings(original, files)
    if device == 'booted':
        raw = sp.check_output(['xcrun','simctl','list','devices','booted','--json'],
                              stderr=sp.DEVNULL,timeout=60,text=True)
        devices = [d['udid'] for k, group in json.loads(raw)['devices'].items() if '.iOS-' in k
                   for d in group if d.get('state') == 'Booted']
        need(len(devices) == 1, 'Use --device with the exact UDID when several simulators are open.')
        device = devices[0]
    result = sp.check_output(['xcrun','simctl','get_app_container',device,'BP.NEXUS.Sprint2','app'],
                             stderr=sp.DEVNULL,timeout=60,text=True).strip()
    app = Path(result)
    need(app.is_absolute() and app.name == 'NEXUS.app' and app.is_dir(), 'Run the hosted NEXUS scheme first.')
    product(app,expected,full)
    print('Installed Simulator app settings, media destination, platform and required resources matched.')
    print('This check does not prove the source revision, network access or account sign-in.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode',choices=['check','check-config','hosted','offline','check-analytics','analytics','verify-installed'])
    parser.add_argument('config',type=Path,nargs='?')
    parser.add_argument('--device',help='Optional booted iOS simulator UDID for verify-installed.')
    args = parser.parse_args()
    if args.mode == 'verify-installed':
        need(args.config is None, 'Use the installed app and direct overlay for this check.')
        installed_product(args.device or 'booted')
        return
    need(not args.device, 'Device selection is only for verify-installed.')
    analytics = args.mode in ('check-analytics','analytics')
    need(bool(args.config) == (analytics or args.mode in ('hosted','check-config')),
         'Supply an external hosted overlay only for the hosted modes.')
    full, files = inputs()
    print('Verified NEXUS handover', MANIFEST[:12],len(files),'inputs')
    expected = dict.fromkeys(FIELDS,'')
    expected['NEXUS_ALLOW_LOCAL_EMULATORS']='NO'
    if args.config:
        expected = config(args.config)
        print('NEXUS handover hosted configuration passed local checks. No connection attempted.')
    client = None
    if analytics:
        client = analytics_client(args.config.with_name('GoogleService-Info.plist'), expected, files[full.PBX])
        print('Private Analytics inputs match. Console linkage and event delivery remain unverified.')
    if args.mode in ('hosted','analytics'):
        # Keep every hosted launcher on the same verified route. Never edit
        # the original private client or pass resolved values as arguments.
        from prepare_cloud import settings
        from scripts.configure_hosted_simulator import write_overlay
        values = settings(expected, files)
        with tempfile.TemporaryDirectory(prefix='NEXUS-compile-',dir=args.config.parent) as tmp:
            overlay = Path(tmp)/'Media.xcconfig'
            write_overlay(overlay, values, SOURCE)
            build(full,files,args.mode,overlay,values,client)
        need(config(args.config) == expected, 'The external input changed.')
    elif args.mode == 'offline':
        build(full,files,args.mode,args.config,expected,client)


if __name__ == '__main__':
    try:
        main()
    except ValueError as e:
        raise SystemExit(str(e) if type(e) is ValueError else 'Invalid input file. Check locally.') from None
    except (OSError, KeyError, TypeError, sp.SubprocessError, plistlib.InvalidFileException):
        raise SystemExit('Stopped. Check the files, active developer tools and private local build folder.') from None
