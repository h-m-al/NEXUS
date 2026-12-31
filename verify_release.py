"""Release 21 • Mac-only acceptance runner. Source stays clean. No hosted test writes."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "scripts"))
from ios_simulator import check_toolchain, ready_simulator, frame_warnings, simulator_frame_warnings
import test_demo_interactions as demo
from native_proof import AUDIT_CASES, CONNECTED, SESSION_CASE, ENFORCEMENT_CASE
import classroom
import prepare_cloud as cloud


def require(ok, message):
    if not ok:
        raise ValueError(message)


def inventory(files):
    for cls, methods in (
        ("DemoInteractionTests", demo.TESTS + AUDIT_CASES),
        ("ConnectedPracticeTests", (SESSION_CASE, ENFORCEMENT_CASE) + tuple(x[1] for x in CONNECTED)),
    ):
        data = files["NEXUSUITests/" + cls + ".swift"].decode()
        actual = re.findall(r"\bfunc\s+(test\w+)\s*\(", data)
        require(sorted("NEXUSUITests/" + cls + "/" + n for n in actual) == sorted(methods),
                "The method inventory differs from the runner. Check the original archive.")
    require(len(demo.TESTS)==5 and len(AUDIT_CASES)==5 and len(CONNECTED)==5, "Unexpected suite size")
    print("Source inventory verified: 5 demo, 5 audit and 7 emulator methods. No native result yet.", flush=True)


def clean_environment(env):
    allowed = {"PATH","HOME","USER","LOGNAME","LANG","TMPDIR","LC_ALL","SHELL",
               "__CF_USER_TEXT_ENCODING","JAVA_HOME","DEVELOPER_DIR"}
    return {k:v for k,v in env.items() if k in allowed}


def local_product(info):
    fields = set(classroom.FIELDS.values()) - {"NexusAllowLocalEmulators"}
    fields.add("NexusApprovedMediaURL")
    require(info.get("CFBundleIdentifier") == "BP.NEXUS.Sprint2.LocalTests"
            and info.get("DTPlatformName") == "iphonesimulator"
            and info.get("MinimumOSVersion") == "26.0" and set(info.get("UIDeviceFamily", [])) == {1,2}
            and info.get("NexusAllowLocalEmulators") == "NO"
            and not any(info.get(field) for field in fields)
            and info.get("FIREBASE_ANALYTICS_COLLECTION_ENABLED") is False,
            "Test product was not isolated. No test was launched.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify inputs only, on any platform.")
    parser.add_argument("--device", choices=("phone","tablet","both"), default="both")
    parser.add_argument("--connected", action="store_true", help="Also run both disposable Firebase suites.")
    parser.add_argument("--config", type=Path, default=Path.home()/"NEXUS-Private/Hosted.xcconfig")
    args = parser.parse_args()
    full, files = classroom.inputs()
    inventory(files)
    if args.check:
        return
    require(sys.platform=="darwin" and platform.machine()=="arm64" and not os.getenv("CI")
            and not os.getenv("GITHUB_ACTIONS"), "Run privately on Apple silicon.")
    os.umask(0o077)
    values = cloud.settings(classroom.config(args.config), files)
    env = clean_environment(os.environ)
    os.environ.clear()
    os.environ.update(env)
    version = subprocess.check_output(["xcodebuild","-version"], text=True, timeout=45)
    sdk = subprocess.check_output(["xcrun","--sdk","iphonesimulator","--show-sdk-version"], text=True, timeout=45).strip()
    swift = subprocess.check_output(["xcrun","swiftc","--version"], text=True, timeout=45)
    check_toolchain(version, sdk, swift)
    print(version.splitlines()[0], "• Simulator SDK", sdk, "•", swift.splitlines()[0], flush=True)
    run = Path(tempfile.mkdtemp(prefix="NEXUS-R21-",dir=Path.home())).resolve()
    project = cloud.stage(run/"Project",files,values)
    derived = run/"DerivedData"
    print("Private project for Run:",project,flush=True)
    print("Keep results and this configured copy private.",flush=True)
    records = {}
    def record(stage, result):
        records[stage] = result
        (run/"results.json").write_text(json.dumps({"source":classroom.MANIFEST,"xcode":version.strip(),
                                      "checks":records},indent=2)+"\n", encoding="utf-8")
        print(stage, result, flush=True)

    def invoke(stage, command, timeout=2400, hosted=False):
        print("Running",stage,flush=True)
        result = subprocess.run(command, cwd=project.parent,env=env,stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,timeout=timeout,text=True,errors="replace")
        # Keep only file names, line numbers and diagnostic types. Do not export user data.
        text = result.stdout
        messages = re.findall(r"(?im)\b(warning|error):",text.lower())
        for file,line,kind in re.findall(r"(?mi)([\w.-]+\.swift):(\d+)(?::\d+)?: (warning|error):",text)[:16]:
            print(file, line, kind)
        warnings,errors = messages.count("warning"),messages.count("error")
        invalid = frame_warnings(text)
        ok = result.returncode==0 and warnings==errors==invalid==0 and (not hosted or "** BUILD SUCCEEDED **" in text)
        record(stage,dict(exit=result.returncode,warnings=warnings,errors=errors,invalidFrames=invalid,clean=ok))
        return result.returncode==0

    for variant in ("Debug","Release"):
        args_build = cloud.build_command(project,derived,variant,False)
        if invoke(variant,args_build,hosted=True):
            product = derived/f"Build/Products/{variant}-iphonesimulator/NEXUS.app"
            cloud.verify_product(product,values,False)
            classroom.product(product,values,full)
            record(variant+" product",True)

    # Always verify the compiled, offline-only bundle BEFORE the first launch.
    def run_local(device, family):
        build = ["xcodebuild","-project",project.name,"-scheme","NEXUS","-configuration","LocalTests",
            "-destination","platform=iOS Simulator,id="+device+",arch=arm64","-derivedDataPath",str(derived),
            "-parallel-testing-enabled","NO","ARCHS=arm64","ONLY_ACTIVE_ARCH=NO"]
        if not invoke(family+" Test build",build+["build-for-testing"]):
            return
        info = derived/"Build/Products/LocalTests-iphonesimulator/NEXUS.app/Info.plist"
        local_product(plistlib.loads(info.read_bytes()))
        record(family+" isolated",True)
        for label,methods in (("demo",demo.TESTS),("audit",AUDIT_CASES)):
            name = family+"-"+label
            result = run/(name+".xcresult")
            ok = invoke(name,build+["-resultBundlePath",str(result),"test-without-building"]
                                  +["-only-testing:"+m for m in methods],1800)
            def decoded(kind):
                return json.loads(subprocess.check_output(
                    ["xcrun","xcresulttool","get","test-results",kind,"--path",str(result)],
                    timeout=120,stderr=subprocess.DEVNULL))
            if ok:
                try:
                    passed = demo.verify_cases(decoded("summary"),decoded("tests"),methods)
                    record(name+" verified methods",len(passed))
                except (ValueError,KeyError,TypeError,subprocess.SubprocessError):
                    record(name+" verified methods",False)
                    print("Unexpected result. Check for missing, skipped, duplicate or failed tests.")
            else:
                print("Open the private",result.name,"in Xcode to inspect failures.",flush=True)

        # Query before the helper releases this disposable device. A runtime can
        # omit transient messages, so also inspect Xcode's live runtime issues.
        count = simulator_frame_warnings(device)
        if count is None:
            print("Simulator frame log unavailable. Inspect runtime issues manually in Xcode.", flush=True)
        record(family+" runtime frame scan", dict(invalidFrames=count,clean=count==0))

    demo.ROOT = project.parent
    with ready_simulator(project.parent,derived,classroom=True) as (phone,runtime,_):
        if args.device in ("phone","both"):
            run_local(phone,"phone")
    if args.device in ("tablet","both"):
        with demo.tablet(runtime,derived) as pad:
            run_local(pad,"tablet")
    if args.connected:
        # Each invocation makes a new disjoint demo-nexus session. No hosted overlay or credentials.
        for mode in ("connected","enforcement"):
            command = [sys.executable,"-B","review_mac.py",mode,"--device",args.device]
            code = subprocess.run(command,cwd=ROOT,env=env).returncode
            record(mode,code==0)
    failed = [name for name,v in records.items() if not (v.get("clean") if isinstance(v,dict) else v)]
    require(not failed,"Review failed or non-clean stages: "+", ".join(failed))
    print("Selected builds and local UI checks passed. Hosted interactions and real audio require people.")
    if not args.connected:
        print("Seven emulator methods were not requested. See docs/NATIVE-CHECKS.md.")


if __name__ == "__main__":
    try:
        main()
    except (OSError,KeyError,RuntimeError,ValueError,subprocess.SubprocessError) as error:
        if isinstance(error,ValueError) and str(error).startswith(("Review failed","Select the full Xcode","Unexpected iOS Simulator SDK","Check the selected Apple Swift compiler")):
            print(str(error))
        raise SystemExit("STOP. Check the last stage, original inputs, private client file, selected Xcode and simulators.")
