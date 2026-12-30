"""Isolated Mac-only services for a fresh demo-nexus session."""
from contextlib import contextmanager
import json
from pathlib import Path
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from native_proof import CheckFailed, require, sha

ROOT = Path(__file__).resolve().parents[1]
BACK = ROOT/'backend'
VERIFY = ROOT/'scripts/verify_session.mjs'
HOSTS = {'FIREBASE_AUTH_EMULATOR_HOST':'127.0.0.1:9099', 'FIRESTORE_EMULATOR_HOST':'127.0.0.1:8080',
         'FIREBASE_DATABASE_EMULATOR_HOST':'127.0.0.1:9000'}
PORTS = (9099,8080,9000,8787,4400,4500,9150)
JARS = {
    'cloud-firestore-emulator-v1.22.0.jar':'9b6498b7f62714d67f48f59b3818883cd682dbcd46b9f59511de81c97bb5166c',
    'firebase-database-emulator-v4.11.2.jar':'b70d99344caf17c98b6f910fa8f6edf32a7c016cb1035e8915f70d38901eb97f'
}


def listening(port):
    try:
        with socket.create_connection(('127.0.0.1',port),.4):
            return True
    except OSError:
        return False


def idle():
    busy = [str(p) for p in PORTS if listening(p)]
    require(not busy, 'Free the local rehearsal ports first. Busy ports ' + ', '.join(busy))


def prerequisites():
    idle()
    executable = shutil.which('firebase')
    require(executable, 'Missing local firebase-tools 15.39.0 on PATH')
    cli = Path(executable).resolve()
    require(cli.name == 'firebase.js' and cli.parts[-3:-1] == ('lib','bin'),
            'Use the local npm firebase-tools bin on PATH')
    package = json.loads((cli.parents[2]/'package.json').read_text())
    require(package.get('name')=='firebase-tools' and package.get('version')=='15.39.0',
            'Local firebase-tools 15.39.0 required')
    require(shutil.which('node') and shutil.which('java'),'Local Node 22+ and Java 21+ required')
    versions = []
    for task, pattern, minimum in [(['node','--version'],r'^v(\d+)',22),
                                   (['java','-version'],r'version "(\d+)',21)]:
        p = subprocess.run(task,capture_output=True,timeout=15,text=True)
        m = re.search(pattern,p.stdout+p.stderr)
        require(p.returncode==0 and m and int(m.group(1))>=minimum,
                'Check the local Node 22+ and Java 21+ installations')
        versions.append(m.group(1))
    cache = Path.home()/'.cache/firebase/emulators'
    for filename, digest in JARS.items():
        jar = cache/filename
        require(jar.is_file() and sha(jar.read_bytes())==digest, 'Missing or changed local emulator file ' + filename)
    config = json.loads((BACK/'firebase.json').read_text())['emulators']
    require(config['ui']['enabled'] is False and config['singleProjectMode'] is True,'Local service settings changed')
    for name,port in [('auth',9099),('database',9000),('firestore',8080),('hub',4400),('logging',4500)]:
        require(config[name]['host']=='127.0.0.1' and config[name]['port']==port,'Local service binding changed')
    print('Verified Node '+versions[0]+', Java '+versions[1]+', Firebase CLI 15.39.0 and both cached emulators',flush=True)
    return cli,cache


def safe_environment(home,cache):
    env = {k:v for k,v in os.environ.items() if k in ('PATH','LANG','LC_ALL','TMPDIR','JAVA_HOME')}
    block = 'http://127.0.0.1:1'
    env.update(CI='true',HOME=str(home),XDG_CONFIG_HOME=str(home/'config'),CLOUDSDK_CONFIG=str(home/'gcloud'),
               FIREBASE_CLI_DISABLE_USAGE='true',NO_UPDATE_NOTIFIER='1',NPM_CONFIG_OFFLINE='true',
               FIREBASE_EMULATORS_PATH=str(cache),NO_PROXY='localhost,127.0.0.1,::1',HTTP_PROXY=block,HTTPS_PROXY=block,
               JAVA_TOOL_OPTIONS='-Djava.net.preferIPv4Stack=true -Dhttp.proxyHost=127.0.0.1 -Dhttps.proxyHost=127.0.0.1 -Dhttp.proxyPort=1 -Dhttps.proxyPort=1',
               NODE_OPTIONS='--require='+json.dumps(str(ROOT/'scripts/loopback.cjs')))
    return env


def stop(proc,grace):
    # Only groups we created. Never signal a process found by a port or a name.
    for sig,wait in [(signal.SIGINT,grace),(signal.SIGTERM,4),(signal.SIGKILL,3)]:
        try:
            os.killpg(proc.pid,sig)
        except ProcessLookupError:
            break
        try:
            proc.wait(timeout=wait)
        except subprocess.TimeoutExpired:
            continue
        try:
            os.killpg(proc.pid,0)
        except ProcessLookupError:
            break
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        raise CheckFailed('A local service did not exit') from None


class Services:
    def __init__(self, env):
        self.env = env
        self.owned = []

    def start(self,command):
        self.owned.append(subprocess.Popen(command,cwd=BACK,env=self.env,stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True))

    def healthy(self):
        require(all(proc.poll() is None for proc in self.owned),'A required local process stopped')
        require(all(listening(port) for port in (9099,8080,9000,8787)), 'A required loopback service is unavailable')

    def check(self,step):
        print('Checking local services / '+step,flush=True)
        command = ['node','tools/seed-demo-journeys.mjs'] if step=='seed' else ['node',str(VERIFY),step]
        # Seeding and developer tools may print test addresses. Keep only the stage.
        result = subprocess.run(command,cwd=BACK,env=self.env,timeout=155,
                                stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        require(result.returncode==0,'Local service check failed at '+step)
        if step in ('ready','seed'):
            require(self.owned[0].poll() is None, 'Local Firebase process ended during startup')
        else:
            self.healthy()
        if step in ('report','pending','approved','appeal','enforced'):
            return json.loads((BACK/'.runtime'/('native-'+step+'.json')).read_text())

    def close(self):
        errors = []
        for index,proc in reversed(list(enumerate(self.owned))):
            try:
                stop(proc,18 if index==0 else 4)
            except (CheckFailed,OSError):
                errors.append(index)
        for _ in range(20):
            if not any(listening(p) for p in PORTS):
                break
            time.sleep(.5)
        require(not errors,'A local process needs manual attention')
        idle()


@contextmanager
def services():
    require(sys.platform=='darwin' and not os.environ.get('CI') and not os.environ.get('GITHUB_ACTIONS'),
            'Requires a private local Mac')
    runtime = BACK/'.runtime'
    fixture = ROOT/'NEXUSUITests/PrivateRehearsalInput.swift'
    require(not runtime.exists() and not runtime.is_symlink() and not fixture.exists() and not fixture.is_symlink(),
            'Use a fresh verified Mac run folder')
    logs = [BACK/name for name in ('firebase-debug.log','database-debug.log','firestore-debug.log','ui-debug.log')]
    require(not any(path.exists() or path.is_symlink() for path in logs),'An old emulator log is present')
    cli,cache = prerequisites()
    with tempfile.TemporaryDirectory(prefix='isolated-home-',dir=ROOT/'build') as hidden:
        s = Services(safe_environment(Path(hidden),cache))
        try:
            s.start(['node',str(cli),'emulators:start','--only','auth,firestore,database','--project','demo-nexus'])
            s.env.update(HOSTS)
            s.check('ready')
            s.check('seed')
            s.start(['node','tools/run-local-workers.mjs','sync-squad-lounges.mjs','process-account-bans.mjs',
                     'coach-fulfillment-worker.mjs','../media/highlight-gateway.mjs'])
            for _ in range(100):
                if listening(8787):
                    break
                time.sleep(.2)
            s.healthy()
            yield s
        finally:
            try:
                s.close()
            finally:
                # Disposable credentials are removed even if XCTest or service startup failed.
                failures = []
                for path in [fixture, runtime, *logs]:
                    try:
                        require(not path.is_symlink(), 'Unexpected link during private cleanup')
                        if path==runtime and path.is_dir() and path.resolve().parent==BACK.resolve():
                            shutil.rmtree(path)
                        elif path.is_file() and path.resolve().parent == path.parent.resolve():
                            path.unlink()
                        if path.exists():
                            failures.append(path.name)
                    except (OSError,CheckFailed):
                        failures.append(path.name)
                require(not failures,'Private cleanup incomplete. Remove this disposable QA folder locally.')
