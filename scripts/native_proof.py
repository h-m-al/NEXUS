"""Validate selected original PNGs only. Never publish raw result bundles."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import stat
import zipfile
import re
import tempfile
import zlib

DEMO = ('admin-review', 'coach-studio', 'player-playback', 'first-shortcut', 'return-shortcut',
        'first-seat', 'return-seat', 'first-local-muted', 'return-local-muted',
        'demo-access','admin-all','admin-confirmation','admin-verification','player-saved','local-leave',
        'coach-offer','booking-requested','booking-confirmed','player-confirmed',
        'local-deafened','local-dock','launch-offline','large-entry',
        'commons-muted-1','commons-muted-2')
AUDIT_CASE = 'NEXUSUITests/DemoInteractionTests/testAccessibilityAcrossEntryReelsEmptySavedAndAdmin'
AUDIT_CASES = (AUDIT_CASE,
    'NEXUSUITests/DemoInteractionTests/testF08CoachReviewCancelAndReject',
    'NEXUSUITests/DemoInteractionTests/testOfflineReportReceiptAcrossRolesAndRelaunch',
    'NEXUSUITests/DemoInteractionTests/testAccessibilityOfDiscoveryOfferAndCoachDashboard',
    'NEXUSUITests/DemoInteractionTests/testAccessibilityOfProfileInboxSquadAndMutedRoom')
AUDIT_STAGES = ('SETUP','ENTRY','ROLES','FEED','SAVED','REPORTS','VERIFY','DECISION',
                'COACHES','OFFER','STUDIO','PROFILE','INBOX','SQUADS','LOUNGE')
BASE_CASE = 'NEXUSUITests/ConnectedPracticeTests/'
SESSION_CASE = BASE_CASE+'testRestoreSessionAndSignOutOnFreshDevice'
CONNECTED = (
    ('report', BASE_CASE+'testParticipantReportAndModeratorProposal',
     ('01-leave-confirmation','02-report-participant','03-private-receipt','04-proposed-suspension'),
     'native-report-id'),
    ('pending', BASE_CASE+'testPlayerSubmitsOriginalClip', ('05-awaiting-review',), 'submitted-clip-id'),
    ('approved', BASE_CASE+'testReviewerApprovesAndSecondPlayerWatches',
     ('06-review-playback','07-second-player-playback'), 'played-clip-id'),
    ('requested', BASE_CASE+'testPlayerChecksQuoteReturnsFromCoachChatAndRequestsSession',
     ('08-session-quote','09-session-request'), 'requested-booking-id'),
    ('confirmed', BASE_CASE+'testCoachConfirmsAndPlayerReopensTheSameSession',
     ('10-coach-confirmed','11-player-confirmed'), 'confirmed-booking-id'),
)


# An isolated test plan, never part of the normal proposal-only run.
ENFORCEMENT_CASE = BASE_CASE+'testSuspensionBlocksReportedPlayerAndAllowsAnother'
ENFORCEMENT = (
    CONNECTED[0],
    ('enforced',ENFORCEMENT_CASE,
     ('05-lounge-denied','06-private-reason','07-eligible-member'),'enforced-report-id'),
)


class CheckFailed(RuntimeError):
    pass


def require(test, message):
    if not test:
        raise CheckFailed(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()



def verify_archive(folder, archive, executable):
    """Re-read every payload from ditto, including signatures and any frameworks."""
    root = Path(folder)
    prefix = root.name + '/'
    expected = {}
    for item in root.rglob('*'):
        require(not item.is_symlink(), 'Unexpected link in simulator bundle')
        if item.is_file():
            expected[prefix + item.relative_to(root).as_posix()] = sha(item.read_bytes())
    require(prefix+executable in expected, 'Missing bundle executable')
    with zipfile.ZipFile(archive) as bundle:
        seen = set()
        for entry in bundle.infolist():
            name = entry.filename
            mode = entry.external_attr >> 16
            require(name.startswith(prefix) and '..' not in PurePosixPath(name).parts and '\\' not in name
                    and ':' not in name and not stat.S_ISLNK(mode) and name.casefold() not in seen,
                    'Untrusted compiled ZIP entry')
            seen.add(name.casefold())
            if entry.is_dir():
                require(entry.file_size == 0, 'Unexpected directory payload')
                continue
            require(expected.pop(name, None) == sha(bundle.read(entry)), 'Compiled ZIP differs from the app')
            if name == prefix+executable:
                require(mode & stat.S_IXUSR, 'Executable permission missing from simulator ZIP')
    require(not expected, 'Files missing from compiled ZIP')


def png(data):
    require(data[:16] == b'\x89PNG\r\n\x1a\n\0\0\0\rIHDR', 'Expected a PNG attachment')
    width, height = [int.from_bytes(data[i:i+4], 'big') for i in (16,20)]
    require(0 < min(width,height) and max(width,height) <= 8192, 'Invalid pixel size')
    require(len(data) >= 45, 'Truncated PNG header')
    depth, color, compression, filter_method, interlace = data[24:29]
    options = {0:(1,2,4,8,16),2:(8,16),3:(1,2,4,8),4:(8,16),6:(8,16)}
    require(depth in options.get(color,()) and compression == filter_method == 0 and interlace in (0,1),
            'Unsupported PNG format')
    channels = {0:1,2:3,3:1,4:2,6:4}[color]
    row_length = 1+(width*depth*channels+7)//8
    offset, compressed = 8, bytearray()
    while offset + 12 <= len(data):
        length = int.from_bytes(data[offset:offset+4],'big')
        end = offset + length + 12
        kind = data[offset+4:offset+8]
        require(end <= len(data) and zlib.crc32(data[offset+4:end-4]) == int.from_bytes(data[end-4:end],'big'),
                'PNG checksum or length mismatch')
        if kind == b'IDAT':
            compressed.extend(data[offset+8:end-4])
        if kind == b'IEND':
            require(length == 0 and compressed and end == len(data),'Incomplete PNG')
            decoder = zlib.decompressobj()
            try:
                content = decoder.decompress(compressed, min(160*1024*1024,height*(width*8+32)+1))
            except zlib.error:
                raise CheckFailed('Unreadable PNG data') from None
            require(decoder.eof and not decoder.unused_data and len(content) >= height,'Truncated PNG scanlines')
            if interlace == 0:
                require(len(content)==height*row_length and all(f<=4 for f in content[::row_length]),
                        'Invalid PNG scanline length or filter')
            return width, height
        offset = end
    raise CheckFailed('Missing final PNG chunk')


def selected_attachments(directory, names):
    path = directory/'manifest.json'
    require(not path.is_symlink() and path.is_file() and path.stat().st_size <= 12*1024*1024,
            'Attachment index missing or too large')
    groups = json.loads(path.read_text(encoding='utf8'))
    chosen, used = {}, set()
    for group in groups:
        for entry in group['attachments']:
            label = entry.get('suggestedHumanReadableName') or entry['exportedFileName']
            for key in names:
                if not re.match(re.escape(key)+r'(?=[._ ]|$)',label):
                    continue
                filename = entry['exportedFileName']
                item = directory/filename
                require(Path(filename).name == filename and '\\' not in filename and ':' not in filename
                        and not entry.get('isAssociatedWithFailure') and not item.is_symlink()
                        and item.is_file() and item.resolve().parent == directory.resolve()
                        and item.stat().st_size <= 40*1024*1024 and key not in chosen and item.resolve() not in used,
                        'Ambiguous, unsafe or failed attachment')
                used.add(item.resolve())
                chosen[key] = item.read_bytes()
    require(set(chosen) == set(names), 'Not every required named attachment was found')
    return chosen


def extract(result, names, command, identity_key=None, expected=None):
    with tempfile.TemporaryDirectory(prefix='local-attachments-',dir=result.parent) as temp:
        folder = Path(temp)/'originals'
        command('read attachments',['xcrun','xcresulttool','export','attachments','--path',str(result),
                '--output-path',str(folder)],120)
        requested = list(names)+([identity_key] if identity_key else [])
        originals = selected_attachments(folder,requested)
        if identity_key:
            require(isinstance(expected,str) and re.fullmatch(r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}',expected)
                    and originals.pop(identity_key).decode('ascii') == expected,
                    'UI attachment and authenticated record disagree')
        sizes = {png(data) for data in originals.values()}
        require(len(sizes)==1 and min(next(iter(sizes))) >= 600, 'Unexpected screenshot resolution')
        # Offline before/after persistence screens may intentionally be pixel identical.
        if identity_key:
            require(len(set(sha(content) for content in originals.values())) == len(names),
                    'Unexpected identical named connected screenshots')
        return originals


def publish(folder, groups, metadata):
    """Only called after all named tests, status checks and cross-checks have passed."""
    require(metadata['mode'] in ('demo','connected','enforcement'),'Unrecognized evidence mode')
    plan = ENFORCEMENT if metadata['mode']=='enforcement' else CONNECTED
    expected = set(DEMO) if metadata['mode']=='demo' else {key for _,_,names,_ in plan for key in names}
    sizes = {png(content) for content in groups.values()}
    require(set(groups) == expected and len(sizes) == 1, 'Incomplete device capture set')
    if metadata['mode'] in ('connected','enforcement'):
        require(len({sha(data) for data in groups.values()}) == len(groups),'Duplicate connected screens')
    require(not folder.exists() and not folder.is_symlink(), 'Use a fresh results path')
    with tempfile.TemporaryDirectory(prefix='screens-',dir=folder.parent) as tmp:
        staged = Path(tmp)/folder.name
        staged.mkdir(exist_ok=False)
        metadata = dict(metadata, pixels=next(iter(sizes)),
                        sha256={key+'.png':sha(data) for key,data in sorted(groups.items())})
        for key,data in sorted(groups.items()):
            p = staged/(key+'.png')
            with p.open('xb') as target:
                target.write(data)
            require(sha(p.read_bytes()) == metadata['sha256'][p.name],'Changed PNG bytes')
        (staged/'verified.json').write_text(json.dumps(metadata,indent=2,sort_keys=True)+'\n',encoding='utf8')
        staged.rename(folder)
