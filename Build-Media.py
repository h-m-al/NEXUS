"""Optional companion for the NEXUS source. Does not change its source, overlay or simulator trust."""
import argparse
import hashlib
import importlib.util
import os
from pathlib import Path
import sys
import tempfile

ORIGIN = 'https://nexus-media.test:9443'
PIN = '6471043d2f91fc23cf6b822ec2e02bd558589298a822653d7556e784f0dc272d'

def need(ok):
    if not ok:
        raise ValueError('Stop and recheck the original NEXUS extraction, gateway address and private overlay.')

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build', action='store_true', help='Build only on the authorized local Mac. Default is offline validation.')
    parser.add_argument('--config', type=Path, default=Path.home()/'NEXUS-Private/Hosted.xcconfig')
    args = parser.parse_args()
    loader = Path(__file__).resolve().with_name('classroom.py')
    need(loader.is_file() and not loader.is_symlink() and hashlib.sha256(loader.read_bytes()).hexdigest()==PIN)
    spec = importlib.util.spec_from_file_location('classroom',loader)
    classroom = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(classroom)
    full, files = classroom.inputs()
    original = classroom.config(args.config)
    from scripts.configure_hosted_simulator import client_settings, write_overlay
    proposed = dict(original)
    proposed['NEXUS_FIREBASE_DATABASE_URL'] = original['NEXUS_FIREBASE_DATABASE_URL'].replace('$()', '')
    proposed['NEXUS_HIGHLIGHT_MEDIA_URL'] = ORIGIN
    verified = client_settings(proposed)
    need(set(verified)==set(original) and verified['NEXUS_ALLOW_LOCAL_EMULATORS']=='NO')
    need([k for k in verified if verified[k] != original[k]]==['NEXUS_HIGHLIGHT_MEDIA_URL'])
    need(verified['NEXUS_HIGHLIGHT_MEDIA_URL'].replace('$()', '')==ORIGIN)
    print('NEXUS verified. Only the HTTPS media destination would change. No network probe performed.')
    if args.build:
        need(sys.platform=='darwin')
        os.umask(0o077)
        with tempfile.TemporaryDirectory(prefix='NEXUS-ephemeral-',dir=args.config.parent) as tmp:
            overlay=Path(tmp)/'Media.xcconfig'
            write_overlay(overlay,verified,classroom.SOURCE)
            classroom.build(full,files,'hosted',overlay,verified)
        need(classroom.config(args.config)==original)

if __name__=='__main__':
    try:
        main()
    except Exception:
        raise SystemExit('Preparation stopped. Check the approved archive, original private overlay and Apple toolchain. Keep logs private.') from None
