"""Rehearse this reviewed tree in a fresh Mac-only copy. No publishing or hosted backend."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import platform
import subprocess
import sys
import tempfile

BASE = Path(__file__).resolve().parent
PBX = "NEXUS.xcodeproj/project.pbxproj"
MANIFEST = BASE / 'scripts' / 'qa-inputs.json'


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def rehearsal_project(data, mode):
    """Remove only the optional SDK references in this disposable copy.
    Auth, Firestore, RTDB and the media gateway are native REST paths.
    Keep the canonical project in each source ZIP unchanged.
    """
    text = data.decode('utf8')
    require(text.count('XCRemoteSwiftPackageReference;') == 1 and 'version = 12.6.0;' in text and
            text.count('productName = Firebase') == 2 and 'productName = FirebaseAnalyticsCore;' in text
            and 'productName = FirebaseCore;' in text, 'Unexpected SDK dependency set')
    ids = [f'47100000000000000000000{i}' for i in range(2,7)]
    lines = text.splitlines(keepends=True)
    removed = [line for line in lines if any(key in line for key in ids)]
    require(len(removed)==9 and all(('Firebase' in line or '47100000000000000000000' in line) for line in removed),
            'Project references changed')
    template = ''.join(l for l in lines if l not in removed)
    require('repositoryURL' not in template and 'https://' not in template and 'packageReferences =' not in template,
            'External package in the offline project')
    key = 'SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor;'
    require(template.count(key)==3 and template.rfind(key)>template.index('LocalTests configuration for PBXNativeTarget'),'Unexpected app build settings')
    require(template.count('HostedDefaults.xcconfig') == 2, 'Unexpected hosted configuration')
    template = template.replace('HostedDefaults.xcconfig','Sprint2.xcconfig')
    policy = {'connected':'YES', 'demo':'NO', 'classroom':'EXPLICIT'}[mode]
    lines = key+'\n\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) NEXUS_LOCAL_QA";'
    lines += '\n\t\t\t\tNEXUS_ALLOW_LOCAL_EMULATORS = '+policy+';'
    return template.replace(key, lines, 2).encode('utf8')



def verify_test_route(files):
    import xml.etree.ElementTree as ET
    config = files["Configuration/LocalTests.xcconfig"].decode().splitlines()
    require([line.strip() for line in config if line.strip() and not line.startswith("//")] == [
        '#include "Sprint2.xcconfig"', 'SUPPORTED_PLATFORMS = iphonesimulator',
        'SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphonesimulator*] = $(inherited) DEBUG NEXUS_LOCAL_QA NEXUS_AUDIT_QA'
    ], "Unexpected UI test settings")
    require(b"#include" not in files["Configuration/Sprint2.xcconfig"] and
            b"Hosted.xcconfig" not in files["Configuration/Sprint2.xcconfig"], "Test overlay must stay offline")
    for project in ("NEXUS.xcodeproj","NEXUS-Class.xcodeproj"):
        pbx = files[project+"/project.pbxproj"].decode()
        require(pbx.count("objectVersion = 77;") == 1 and
                pbx.count("preferredProjectObjectVersion = 77;") == 1 and
                pbx.count("IPHONEOS_DEPLOYMENT_TARGET = 26.0;") == 3 and
                pbx.count("IPHONEOS_DEPLOYMENT_TARGET") == 3 and
                pbx.count("SDKROOT = iphoneos;") == 2 and pbx.count("SDKROOT = iphonesimulator;") == 1 and
                pbx.count("SWIFT_VERSION = 5.0;") == 6 and
                pbx.count('TARGETED_DEVICE_FAMILY = "1,2";') == 6 and
                pbx.count("isa = PBXFileSystemSynchronizedRootGroup;") == 2,
                "Check project format, deployment target, device families and language mode")
        ref = "F19000000000000000000001"
        require(pbx.count("path = Configuration/LocalTests.xcconfig;")==1 and
                pbx.count("baseConfigurationReference = "+ref+";")==2 and
                pbx.count("name = LocalTests;")==3 and
                pbx.count("PRODUCT_BUNDLE_IDENTIFIER = BP.NEXUS.Sprint2.LocalTests;")==1 and
                pbx.count("PRODUCT_BUNDLE_IDENTIFIER = BP.NEXUS.Sprint2.LocalTests.UITests;")==1,
                "Missing isolated simulator configuration")
        for part in pbx.split("isa = XCBuildConfiguration;")[1:]:
            section = part.split("\\n\\t\\t};",1)[0]
            bound = ("baseConfigurationReference = "+ref+";") in section
            require(bound == ("PRODUCT_BUNDLE_IDENTIFIER =" in section and "name = LocalTests;" in section),
                    "Private and local targets must stay separate")
        scheme = ET.fromstring(files[project+"/xcshareddata/xcschemes/NEXUS.xcscheme"])
        action = scheme.find("TestAction")
        require(action.get("buildConfiguration")=="LocalTests" and
                action.get("shouldUseLaunchSchemeArgsEnv")=="NO" and
                scheme.find("LaunchAction").get("buildConfiguration")=="Debug" and
                scheme.find("ArchiveAction").get("buildConfiguration")=="Release",
                "Run, Test or Archive uses the wrong configuration")


def verified():
    require(MANIFEST.resolve() == MANIFEST, 'Unexpected manifest link')
    records = json.loads(MANIFEST.read_bytes())
    require(isinstance(records, dict) and len({name.casefold() for name in records}) == len(records),
            'Invalid or ambiguous manifest')
    files = {}
    for key, expected in records.items():
        name = PurePosixPath(key)
        require(name.as_posix() == key and not name.is_absolute() and '..' not in name.parts and ':' not in key and '\\' not in key,
                'Unsafe test input')
        path = BASE / key
        require(path.resolve() == path and path.is_file(), 'Missing or linked test input ' + key)
        data = path.read_bytes()
        require(digest(data) == expected, 'Changed test input ' + key)
        files[key] = data
    require({PBX,'backend/firebase.json','NEXUSUITests/ConnectedPracticeTests.swift',
             'NEXUSUITests/DemoInteractionTests.swift','scripts/private_mac.py'} <= files.keys(),
            'Missing application or test inputs')
    forbidden = {'Hosted.xcconfig','Local.xcconfig','GoogleService-Info.plist','PrivateRehearsalInput.swift','.runtime',
                 '.env','node_modules','xcuserdata','.git'}
    require(all(not forbidden.intersection(PurePosixPath(k).parts) for k in files), 'Private input in manifest')
    # Xcode synchronized groups automatically pick up extra files. An unlisted file
    # in one of these directories makes a direct build differ from the tested copy.
    for folder in ('NEXUS', 'NEXUSUITests', 'Configuration'):
        for path in (BASE / folder).rglob('*'):
            require(not path.is_symlink(), 'Unexpected link in ' + folder)
            if path.is_file() and path.name != '.DS_Store':
                require(path.relative_to(BASE).as_posix() in files, 'Unlisted project input in ' + folder)
    verify_test_route(files)
    offline = 'NEXUS-Class.xcodeproj/project.pbxproj' 
    scheme = '/xcshareddata/xcschemes/NEXUS.xcscheme'
    require(files[offline].splitlines() == rehearsal_project(files[PBX], 'classroom').splitlines(),
            'Offline project diverges from full project')
    require(files['NEXUS-Class.xcodeproj'+scheme].splitlines() ==
            files['NEXUS.xcodeproj'+scheme].replace(b'NEXUS.xcodeproj', b'NEXUS-Class.xcodeproj').splitlines(),
            'Offline scheme differs from the shared scheme')
    return files


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('operation', choices=('verify','demo','accessibility','connected','enforcement'))
    parser.add_argument('--device', choices=('phone','tablet','both'), default='both')
    parser.add_argument('--check-host', action='store_true')
    args = parser.parse_args()
    original = verified()
    projects = {mode: rehearsal_project(original[PBX], mode) for mode in ('demo','connected')}
    for mode, data in projects.items():
        require(data.count(b'NEXUS_LOCAL_QA') == 2 and
                data.count(b'NEXUS_ALLOW_LOCAL_EMULATORS = '+(b'YES' if mode=='connected' else b'NO')+b';') == 2,
                'Unexpected rehearsal configuration')
    if args.operation == 'verify':
        print('Checked the listed inputs and both disposable Xcode configurations. No native execution.')
        return
    require(sys.platform == 'darwin' and platform.machine() == 'arm64'
            and not os.getenv('CI') and not os.getenv('GITHUB_ACTIONS'), 'Use a private Apple silicon Mac.')
    os.umask(0o077)
    mode = 'demo' if args.operation in ('demo','accessibility') else 'connected'
    local = dict(original)
    local[PBX] = projects[mode]
    scheme = "NEXUS.xcodeproj/xcshareddata/xcschemes/NEXUS.xcscheme"
    require(local[scheme].count(b'<TestAction buildConfiguration="LocalTests"') == 1,
            "Unexpected installed test action")
    local[scheme] = local[scheme].replace(b'<TestAction buildConfiguration="LocalTests"',
                                         b'<TestAction buildConfiguration="Debug"')
    manifest = digest(MANIFEST.read_bytes())
    tag = manifest[:12]
    run = Path(tempfile.mkdtemp(prefix='QA-'+tag+'-', dir=BASE.parent)).resolve()
    for name, data in local.items():
        path = run / name
        require(run in path.resolve().parents, 'Unexpected destination')
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open('xb') as handle:
            handle.write(data)
        require(path.read_bytes() == data, 'Input copy mismatch')
    description = {'mode':mode, 'source':tag, 'manifest':manifest, 'project':digest(local[PBX]),
                   'files':{n:digest(data) for n,data in local.items()}}
    (run/'LOCAL-QA.json').write_text(json.dumps(description,indent=2,sort_keys=True)+'\n',encoding='utf8')
    print('Private run folder', run, flush=True)
    print('Only the disposable Xcode project settings differ. Analytics excluded from this run.',flush=True)
    keep = {'HOME','PATH','USER','LOGNAME','TMPDIR','LANG','DEVELOPER_DIR','LC_ALL','SHELL',
            '__CF_USER_TEXT_ENCODING','JAVA_HOME'}
    safe = {k:v for k,v in os.environ.items() if k in keep}
    safe['PATH'] = str(BASE/'backend/node_modules/.bin') + os.pathsep + os.environ.get('PATH','')
    safe.update(GIT_TERMINAL_PROMPT='0', GIT_ALLOW_PROTOCOL='file', GIT_CONFIG_NOSYSTEM='1',
                GIT_CONFIG_GLOBAL='/dev/null', SWIFTPM_DISABLE_UPDATE_CHECK='1', PYTHONDONTWRITEBYTECODE='1',
                NEXUS_LOCAL_RUN=run.name)
    rc = subprocess.call([sys.executable,'-B','scripts/private_mac.py',args.operation,'--device',args.device]
                         + (['--check-host'] if args.check_host else []), cwd=run,env=safe)
    require(rc == 0,'Check the private run folder and build/QA.txt. No pass assumed.')
    require(all((run/n).read_bytes() == data for n,data in local.items()),'Input changed during rehearsal')
    print('Completed', args.operation, 'host check' if args.check_host else 'rehearsal')


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        sys.exit(str(exc) if type(exc) is ValueError else 'Check local inputs, permissions and prerequisites.')
